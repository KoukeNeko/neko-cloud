//! Shared building blocks: running blocking API calls off the main thread, images from the NAS,
//! toasts, and the small widgets every page uses.

use crate::api::Session;
use adw::prelude::*;
use gtk::subclass::prelude::ObjectSubclassIsExt;
use gtk::{gdk, gdk_pixbuf, gio, glib};
use std::cell::RefCell;
use std::collections::HashMap;
use std::rc::Rc;

/// Runs `work` on a worker thread and hands its result to `done` on the main thread.
pub fn spawn<T: Send + 'static>(
    work: impl FnOnce() -> T + Send + 'static,
    done: impl FnOnce(T) + 'static,
) {
    glib::spawn_future_local(async move {
        match gio::spawn_blocking(work).await {
            Ok(v) => done(v),
            Err(_) => eprintln!("background task panicked"),
        }
    });
}

/// Run with a cover once it is decoded (None when it couldn't be).
type OnTexture = Box<dyn FnOnce(Option<gdk::Texture>)>;

thread_local! {
    /// Covers and thumbnails already decoded, by API path and size; a page revisit draws them at once.
    // shortcut: never evicts; fine for libraries of a few thousand covers at ≤ 600 px, add an LRU past that.
    static TEXTURES: RefCell<HashMap<String, Option<gdk::Texture>>> = RefCell::new(HashMap::new());
    static WAITING: RefCell<HashMap<String, Vec<OnTexture>>> = RefCell::new(HashMap::new());
    /// At most a handful of image downloads at once, so scrolling a grid doesn't queue hundreds of requests.
    static POOL: glib::ThreadPool = glib::ThreadPool::shared(Some(6)).expect("thread pool");
}

/// Decodes an image scaled down to fit `max` pixels, off the main thread.
pub fn decode(bytes: Vec<u8>, max: i32) -> Option<gdk::Texture> {
    let stream = gio::MemoryInputStream::from_bytes(&glib::Bytes::from_owned(bytes));
    let pb =
        gdk_pixbuf::Pixbuf::from_stream_at_scale(&stream, max, max, true, gio::Cancellable::NONE)
            .ok()?;
    let format = if pb.has_alpha() {
        gdk::MemoryFormat::R8g8b8a8
    } else {
        gdk::MemoryFormat::R8g8b8
    };
    Some(
        gdk::MemoryTexture::new(
            pb.width(),
            pb.height(),
            format,
            &pb.read_pixel_bytes(),
            pb.rowstride() as usize,
        )
        .upcast(),
    )
}

/// The image at an API path, at most `max` pixels on its longer side; None when there is none.
pub fn texture(
    s: &Session,
    path: &str,
    query: &[(&str, &str)],
    max: i32,
    done: impl FnOnce(Option<gdk::Texture>) + 'static,
) {
    let key = format!("{path}?{query:?}@{max}");
    if let Some(hit) = TEXTURES.with(|t| t.borrow().get(&key).cloned()) {
        return done(hit);
    }
    let first = WAITING.with(|w| {
        let mut w = w.borrow_mut();
        let list = w.entry(key.clone()).or_default();
        list.push(Box::new(done));
        list.len() == 1
    });
    if !first {
        return; // already on its way
    }
    let (s, path) = (s.clone(), path.to_string());
    let query: Vec<(String, String)> = query
        .iter()
        .map(|(k, v)| (k.to_string(), v.to_string()))
        .collect();
    let job = POOL.with(|p| {
        p.push_future(move || {
            let q: Vec<(&str, &str)> = query
                .iter()
                .map(|(k, v)| (k.as_str(), v.as_str()))
                .collect();
            s.bytes(&path, &q).ok().and_then(|b| decode(b, max))
        })
    });
    glib::spawn_future_local(async move {
        let tex = match job {
            Ok(f) => f.await.ok().flatten(),
            Err(_) => None,
        };
        TEXTURES.with(|t| t.borrow_mut().insert(key.clone(), tex.clone()));
        for cb in WAITING
            .with(|w| w.borrow_mut().remove(&key))
            .unwrap_or_default()
        {
            cb(tex.clone());
        }
    });
}

/// Forgets every decoded image, after signing out.
pub fn clear_textures() {
    TEXTURES.with(|t| t.borrow_mut().clear());
}

/// A rounded square that shows an image from the NAS once it arrives, or `fallback_icon` without one.
pub fn art(size: i32, radius_class: &str, fallback_icon: &str) -> (gtk::Overlay, gtk::Picture) {
    let pic = gtk::Picture::builder()
        .content_fit(gtk::ContentFit::Cover)
        .can_shrink(true)
        .build();
    let holder = gtk::Overlay::builder()
        .overflow(gtk::Overflow::Hidden)
        .css_classes(["art", radius_class])
        .build();
    let icon = gtk::Image::from_icon_name(fallback_icon);
    icon.add_css_class("art-fallback");
    holder.set_child(Some(&icon));
    holder.add_overlay(&pic);
    if size > 0 {
        holder.set_size_request(size, size);
        // Kept square in a taller row.
        holder.set_valign(gtk::Align::Center);
    }
    (holder, pic)
}

/// Loads a cover into `pic`; the picture keeps whatever it showed if the image is missing.
pub fn load_into(pic: &gtk::Picture, s: &Session, path: &str, max: i32) {
    let weak = pic.downgrade();
    texture(s, path, &[], max, move |t| {
        if let (Some(p), Some(t)) = (weak.upgrade(), t) {
            p.set_paintable(Some(&t));
        }
    });
}

mod square_imp {
    use gtk::{glib, prelude::*, subclass::prelude::*};

    #[derive(Default)]
    pub struct Square;

    #[glib::object_subclass]
    impl ObjectSubclass for Square {
        const NAME: &'static str = "NekoSquare";
        type Type = super::Square;
        type ParentType = gtk::Widget;
    }

    impl ObjectImpl for Square {
        fn dispose(&self) {
            while let Some(c) = self.obj().first_child() {
                c.unparent();
            }
        }
    }

    impl WidgetImpl for Square {
        fn request_mode(&self) -> gtk::SizeRequestMode {
            gtk::SizeRequestMode::HeightForWidth
        }

        fn measure(&self, orientation: gtk::Orientation, for_size: i32) -> (i32, i32, i32, i32) {
            let Some(c) = self.obj().first_child() else {
                return (0, 0, -1, -1);
            };
            let (min, nat, _, _) = c.measure(orientation, -1);
            if orientation == gtk::Orientation::Vertical && for_size >= 0 {
                let side = for_size.max(min);
                return (side, side, -1, -1);
            }
            (min, nat, -1, -1)
        }

        fn size_allocate(&self, width: i32, height: i32, baseline: i32) {
            if let Some(c) = self.obj().first_child() {
                c.allocate(width, height, baseline, None);
            }
        }
    }
}

glib::wrapper! {
    /// A square that keeps its width as its height, for cover grids whose columns stretch.
    /// (`gtk::AspectFrame` doesn't trade height for width, so in a column it collapses.)
    pub struct Square(ObjectSubclass<square_imp::Square>)
        @extends gtk::Widget,
        @implements gtk::Accessible, gtk::Buildable, gtk::ConstraintTarget;
}

mod flow_imp {
    use gtk::{glib, graphene, gsk, prelude::*, subclass::prelude::*};
    use std::cell::RefCell;

    #[derive(Default)]
    pub struct Flow {
        /// How far each child is drawn above its place, in pixels.
        pub lifts: RefCell<Vec<f32>>,
    }

    #[glib::object_subclass]
    impl ObjectSubclass for Flow {
        const NAME: &'static str = "NekoFlow";
        type Type = super::Flow;
        type ParentType = gtk::Widget;
    }

    impl ObjectImpl for Flow {
        fn dispose(&self) {
            while let Some(c) = self.obj().first_child() {
                c.unparent();
            }
        }
    }

    impl Flow {
        /// Children at their natural widths, wrapped onto lines no wider than `width`:
        /// each line's children with their widths, and the line's height.
        fn lines(&self, width: i32) -> Vec<(Vec<(gtk::Widget, i32)>, i32)> {
            let mut lines: Vec<(Vec<(gtk::Widget, i32)>, i32)> = vec![];
            let mut x = 0;
            let mut c = self.obj().first_child();
            while let Some(w) = c {
                c = w.next_sibling();
                if !w.should_layout() {
                    continue;
                }
                let cw = w.measure(gtk::Orientation::Horizontal, -1).1;
                let ch = w.measure(gtk::Orientation::Vertical, cw).1;
                if lines.is_empty() || (x > 0 && x + cw > width) {
                    lines.push((vec![], 0));
                    x = 0;
                }
                let line = lines.last_mut().unwrap();
                line.0.push((w, cw));
                line.1 = line.1.max(ch);
                x += cw;
            }
            lines
        }
    }

    impl WidgetImpl for Flow {
        fn request_mode(&self) -> gtk::SizeRequestMode {
            gtk::SizeRequestMode::HeightForWidth
        }

        fn measure(&self, orientation: gtk::Orientation, for_size: i32) -> (i32, i32, i32, i32) {
            if orientation == gtk::Orientation::Horizontal {
                let (mut min, mut nat) = (0, 0);
                let mut c = self.obj().first_child();
                while let Some(w) = c {
                    let (m, n, _, _) = w.measure(orientation, -1);
                    min = min.max(m);
                    nat += n;
                    c = w.next_sibling();
                }
                return (min, nat, -1, -1);
            }
            let h: i32 = self
                .lines(if for_size < 0 { i32::MAX } else { for_size })
                .iter()
                .map(|l| l.1)
                .sum();
            (h, h, -1, -1)
        }

        fn size_allocate(&self, width: i32, _height: i32, _baseline: i32) {
            let lifts = self.lifts.borrow();
            let mut i = 0;
            let mut y = 0;
            for (line, h) in self.lines(width) {
                let mut x = 0;
                for (w, cw) in line {
                    let lift = lifts.get(i).copied().unwrap_or(0.0);
                    let at = gsk::Transform::new()
                        .translate(&graphene::Point::new(x as f32, y as f32 - lift));
                    w.allocate(cw, h, -1, Some(at));
                    x += cw;
                    i += 1;
                }
                y += h;
            }
        }
    }
}

glib::wrapper! {
    /// Children laid out left to right, wrapping onto new lines: ruby pieces of a lyric line.
    pub struct Flow(ObjectSubclass<flow_imp::Flow>)
        @extends gtk::Widget,
        @implements gtk::Accessible, gtk::Buildable, gtk::ConstraintTarget;
}

impl Flow {
    pub fn new() -> Flow {
        glib::Object::new()
    }

    pub fn append(&self, child: &impl IsA<gtk::Widget>) {
        child.set_parent(self);
    }

    /// Draws each child `lifts[i]` pixels above its place, without moving the others.
    pub fn set_lifts(&self, lifts: Vec<f32>) {
        let imp = self.imp();
        if *imp.lifts.borrow() != lifts {
            *imp.lifts.borrow_mut() = lifts;
            self.queue_allocate();
        }
    }
}

mod lines_imp {
    use gtk::{glib, graphene, gsk, prelude::*, subclass::prelude::*};
    use std::cell::{Cell, RefCell};

    #[derive(Default)]
    pub struct Lines {
        pub spacing: Cell<i32>,
        /// How far each child is drawn below its place, in pixels.
        pub offsets: RefCell<Vec<f32>>,
        /// Where the last layout put each child.
        pub tops: RefCell<Vec<f32>>,
    }

    #[glib::object_subclass]
    impl ObjectSubclass for Lines {
        const NAME: &'static str = "NekoLines";
        type Type = super::Lines;
        type ParentType = gtk::Widget;
    }

    impl ObjectImpl for Lines {
        fn dispose(&self) {
            while let Some(c) = self.obj().first_child() {
                c.unparent();
            }
        }
    }

    impl WidgetImpl for Lines {
        fn request_mode(&self) -> gtk::SizeRequestMode {
            gtk::SizeRequestMode::HeightForWidth
        }

        fn measure(&self, orientation: gtk::Orientation, for_size: i32) -> (i32, i32, i32, i32) {
            let (mut min, mut nat) = (0, 0);
            let mut c = self.obj().first_child();
            while let Some(w) = c {
                c = w.next_sibling();
                if !w.should_layout() {
                    continue;
                }
                let (m, n, _, _) = w.measure(orientation, for_size);
                if orientation == gtk::Orientation::Horizontal {
                    (min, nat) = (min.max(m), nat.max(n));
                } else if n > 0 {
                    // Collapsed children take no gap.
                    let gap = if nat > 0 { self.spacing.get() } else { 0 };
                    (min, nat) = (min + m + gap, nat + n + gap);
                }
            }
            (min, nat, -1, -1)
        }

        fn size_allocate(&self, width: i32, height: i32, _baseline: i32) {
            let offsets = self.offsets.borrow();
            // Room left over goes to the first child that expands, as in a box.
            let mut spare = (height - self.measure(gtk::Orientation::Vertical, width).1).max(0);
            let mut tops = vec![];
            let mut y = 0;
            let mut c = self.obj().first_child();
            while let Some(w) = c {
                c = w.next_sibling();
                if !w.should_layout() {
                    continue;
                }
                let mut h = w.measure(gtk::Orientation::Vertical, width).1;
                if w.compute_expand(gtk::Orientation::Vertical) {
                    h += std::mem::take(&mut spare);
                }
                if h > 0 && y > 0 {
                    y += self.spacing.get();
                }
                let off = offsets.get(tops.len()).copied().unwrap_or(0.0);
                tops.push(y as f32);
                let at =
                    gsk::Transform::new().translate(&graphene::Point::new(0.0, y as f32 + off));
                w.allocate(width, h, -1, Some(at));
                y += h;
            }
            *self.tops.borrow_mut() = tops;
        }
    }
}

glib::wrapper! {
    /// Children stacked top to bottom, each of which can be drawn off its place: lyric lines
    /// rippling into a new scroll position.
    pub struct Lines(ObjectSubclass<lines_imp::Lines>)
        @extends gtk::Widget,
        @implements gtk::Accessible, gtk::Buildable, gtk::ConstraintTarget;
}

impl Lines {
    pub fn new(spacing: i32) -> Lines {
        let l: Lines = glib::Object::new();
        l.imp().spacing.set(spacing);
        l
    }

    pub fn append(&self, child: &impl IsA<gtk::Widget>) {
        child.set_parent(self);
    }

    pub fn clear(&self) {
        while let Some(c) = self.first_child() {
            c.unparent();
        }
        self.imp().tops.borrow_mut().clear();
        self.imp().offsets.borrow_mut().clear();
    }

    /// Where the last layout put the `i`th child, in this widget's coordinates.
    pub fn top(&self, i: usize) -> Option<f32> {
        self.imp().tops.borrow().get(i).copied()
    }

    /// Whether the children have been laid out since they were added.
    pub fn laid_out(&self, n: usize) -> bool {
        self.imp().tops.borrow().len() == n
    }

    /// Draws child `i` `offsets[i]` pixels below its place.
    pub fn set_offsets(&self, offsets: Vec<f32>) {
        let imp = self.imp();
        if *imp.offsets.borrow() != offsets {
            *imp.offsets.borrow_mut() = offsets;
            self.queue_allocate();
        }
    }
}

mod blurred_imp {
    use gtk::{glib, graphene, prelude::*, subclass::prelude::*};
    use std::cell::Cell;

    #[derive(Default)]
    pub struct Blurred {
        pub radius: Cell<f64>,
    }

    #[glib::object_subclass]
    impl ObjectSubclass for Blurred {
        const NAME: &'static str = "NekoBlurred";
        type Type = super::Blurred;
        type ParentType = gtk::Widget;
    }

    impl ObjectImpl for Blurred {
        fn dispose(&self) {
            while let Some(c) = self.obj().first_child() {
                c.unparent();
            }
        }
    }

    impl WidgetImpl for Blurred {
        // A wrapping child's height depends on its width; GTK measures that only if asked.
        fn request_mode(&self) -> gtk::SizeRequestMode {
            self.obj()
                .first_child()
                .map_or(gtk::SizeRequestMode::ConstantSize, |c| c.request_mode())
        }

        fn measure(&self, orientation: gtk::Orientation, for_size: i32) -> (i32, i32, i32, i32) {
            self.obj()
                .first_child()
                .map_or((0, 0, -1, -1), |c| c.measure(orientation, for_size))
        }

        fn size_allocate(&self, width: i32, height: i32, baseline: i32) {
            if let Some(c) = self.obj().first_child() {
                c.allocate(width, height, baseline, None);
            }
        }

        // GSK redoes a blur node on every frame it draws, even one that only moved; at 2x a
        // pane of blurred lyric lines took 30 ms a frame. So the blur is drawn once into a
        // texture, here, which runs only when the child changes; moving it reuses the texture.
        // A sharp line goes through a texture too: the lines' CSS scale transition would
        // otherwise draw its text at a new size each frame, and GTK loads a font for each.
        fn snapshot(&self, s: &gtk::Snapshot) {
            let o = self.obj();
            let Some(child) = o.first_child() else { return };
            let r = self.radius.get();
            let native = o.native();
            let renderer = native.as_ref().and_then(|n| n.renderer());
            // Sharp while pointed at: the lyric lines' :hover colour redraws them, and this with them.
            let hovered = o.state_flags().contains(gtk::StateFlags::PRELIGHT);
            let (Some(renderer), true) = (renderer, !hovered) else {
                return o.snapshot_child(&child, s);
            };
            let scale = native.and_then(|n| n.surface()).map_or(1.0, |s| s.scale()) as f32;
            // `r` is CSS blur()'s, a standard deviation; GSK takes twice that. It fades out by 3σ.
            // A sharp line keeps room for the sung line's 10px glow (style.css).
            let m = (3.0 * r as f32).max(12.0);
            let (w, h) = (o.width() as f32 + 2.0 * m, o.height() as f32 + 2.0 * m);
            let sub = gtk::Snapshot::new();
            sub.scale(scale, scale);
            if r > 0.0 {
                sub.push_blur(2.0 * r);
            }
            o.snapshot_child(&child, &sub);
            if r > 0.0 {
                sub.pop();
            }
            let Some(node) = sub.to_node() else { return };
            let area = graphene::Rect::new(-m * scale, -m * scale, w * scale, h * scale);
            let texture = renderer.render_texture(node, Some(&area));
            s.append_texture(&texture, &graphene::Rect::new(-m, -m, w, h));
        }
    }
}

glib::wrapper! {
    /// Its child blurred by `radius` (0: sharp), and sharp while the pointer is over it.
    pub struct Blurred(ObjectSubclass<blurred_imp::Blurred>)
        @extends gtk::Widget,
        @implements gtk::Accessible, gtk::Buildable, gtk::ConstraintTarget;
}

impl Blurred {
    pub fn new(child: &impl IsA<gtk::Widget>) -> Blurred {
        let b: Blurred = glib::Object::new();
        child.set_parent(&b);
        b
    }

    pub fn set_radius(&self, r: f64) {
        if self.imp().radius.replace(r) != r {
            self.queue_draw();
        }
    }
}

mod fade_imp {
    use gtk::{gdk, glib, graphene, gsk, prelude::*, subclass::prelude::*};

    #[derive(Default)]
    pub struct FadeRight;

    #[glib::object_subclass]
    impl ObjectSubclass for FadeRight {
        const NAME: &'static str = "NekoFadeRight";
        type Type = super::FadeRight;
        type ParentType = gtk::Widget;
    }

    impl ObjectImpl for FadeRight {
        fn dispose(&self) {
            while let Some(c) = self.obj().first_child() {
                c.unparent();
            }
        }
    }

    impl WidgetImpl for FadeRight {
        fn measure(&self, orientation: gtk::Orientation, for_size: i32) -> (i32, i32, i32, i32) {
            self.obj()
                .first_child()
                .map_or((0, 0, -1, -1), |c| c.measure(orientation, for_size))
        }

        fn size_allocate(&self, width: i32, height: i32, baseline: i32) {
            if let Some(c) = self.obj().first_child() {
                c.allocate(width, height, baseline, None);
            }
        }

        // The Mac stage's mask: solid to 35 %, then fading out by the right edge.
        fn snapshot(&self, s: &gtk::Snapshot) {
            let (w, h) = (self.obj().width() as f32, self.obj().height() as f32);
            let stop = |at: f32, a: f32| gsk::ColorStop::new(at, gdk::RGBA::new(0.0, 0.0, 0.0, a));
            s.push_mask(gsk::MaskMode::Alpha);
            s.append_linear_gradient(
                &graphene::Rect::new(0.0, 0.0, w, h),
                &graphene::Point::new(0.0, 0.0),
                &graphene::Point::new(w, 0.0),
                &[
                    stop(0.35, 1.0),
                    stop(0.65, 0.6),
                    stop(0.85, 0.18),
                    stop(1.0, 0.0),
                ],
            );
            s.pop();
            self.parent_snapshot(s);
            s.pop();
        }
    }
}

glib::wrapper! {
    /// Its child, fading out toward the right edge into whatever is behind it.
    pub struct FadeRight(ObjectSubclass<fade_imp::FadeRight>)
        @extends gtk::Widget,
        @implements gtk::Accessible, gtk::Buildable, gtk::ConstraintTarget;
}

mod ruby_imp {
    use gtk::{glib, graphene, gsk, prelude::*, subclass::prelude::*};

    #[derive(Default)]
    pub struct Ruby;

    #[glib::object_subclass]
    impl ObjectSubclass for Ruby {
        const NAME: &'static str = "NekoRuby";
        type Type = super::Ruby;
        type ParentType = gtk::Widget;
    }

    impl ObjectImpl for Ruby {
        fn dispose(&self) {
            while let Some(c) = self.obj().first_child() {
                c.unparent();
            }
        }
    }

    impl Ruby {
        fn parts(&self) -> Option<(gtk::Widget, gtk::Widget)> {
            let o = self.obj();
            Some((o.first_child()?, o.last_child()?))
        }
    }

    impl WidgetImpl for Ruby {
        fn measure(&self, orientation: gtk::Orientation, for_size: i32) -> (i32, i32, i32, i32) {
            let Some((kana, text)) = self.parts() else {
                return (0, 0, -1, -1);
            };
            let (min, nat, _, _) = text.measure(orientation, for_size);
            if orientation == gtk::Orientation::Horizontal {
                // The reading never widens its kanji.
                return (min, nat, -1, -1);
            }
            let k = kana.measure(orientation, -1).1;
            (min + k, nat + k, -1, -1)
        }

        // As the Mac's RubyRenderer: the reading may overhang by half its size, then is squeezed.
        fn size_allocate(&self, width: i32, height: i32, _baseline: i32) {
            let Some((kana, text)) = self.parts() else {
                return;
            };
            let kh = kana.measure(gtk::Orientation::Vertical, -1).1;
            let kw = kana.measure(gtk::Orientation::Horizontal, -1).1.max(1);
            text.allocate(
                width,
                height - kh,
                -1,
                Some(gsk::Transform::new().translate(&graphene::Point::new(0.0, kh as f32))),
            );
            // A line of text is about 1.2 font sizes tall.
            let drawn = (kw as f32).min(width as f32 + kh as f32 / 2.4);
            // Kept inside the line, which the lyrics' scroll view clips: the first and last
            // kanji push a wider reading inward.
            let mut x = (width as f32 - drawn) / 2.0;
            let o = self.obj();
            if let Some(line) = o.parent() {
                let left = o
                    .compute_point(&line, &graphene::Point::new(0.0, 0.0))
                    .map_or(0.0, |p| p.x());
                x = x.min(line.width() as f32 - left - drawn).max(-left);
            }
            let t = gsk::Transform::new()
                .translate(&graphene::Point::new(x, 0.0))
                .scale(drawn / kw as f32, 1.0);
            kana.allocate(kw, kh, -1, Some(t));
        }
    }
}

glib::wrapper! {
    /// A word with its reading above it, as ruby text.
    pub struct Ruby(ObjectSubclass<ruby_imp::Ruby>)
        @extends gtk::Widget,
        @implements gtk::Accessible, gtk::Buildable, gtk::ConstraintTarget;
}

pub fn ruby(kana: &impl IsA<gtk::Widget>, text: &impl IsA<gtk::Widget>) -> Ruby {
    let r: Ruby = glib::Object::new();
    kana.set_parent(&r);
    text.set_parent(&r);
    r
}

mod glass_imp {
    use gtk::{glib, graphene, gsk, prelude::*, subclass::prelude::*};
    use std::cell::RefCell;

    #[derive(Default)]
    pub struct Glass {
        pub backdrop: RefCell<Option<(gtk::Widget, gtk::WidgetPaintable)>>,
    }

    #[glib::object_subclass]
    impl ObjectSubclass for Glass {
        const NAME: &'static str = "NekoGlass";
        type Type = super::Glass;
        type ParentType = gtk::Widget;
    }

    impl ObjectImpl for Glass {
        fn dispose(&self) {
            while let Some(c) = self.obj().first_child() {
                c.unparent();
            }
        }
    }

    impl WidgetImpl for Glass {
        fn measure(&self, orientation: gtk::Orientation, for_size: i32) -> (i32, i32, i32, i32) {
            self.obj()
                .first_child()
                .filter(|c| c.is_visible())
                .map_or((0, 0, -1, -1), |c| c.measure(orientation, for_size))
        }

        fn size_allocate(&self, width: i32, height: i32, baseline: i32) {
            if let Some(c) = self.obj().first_child() {
                c.allocate(width, height, baseline, None);
            }
        }

        // The page behind, blurred inside the child's pill; the child's own translucent
        // background then tints it, as the Mac's glassEffect.
        fn snapshot(&self, s: &gtk::Snapshot) {
            let o = self.obj();
            let Some(child) = o.first_child().filter(|c| c.is_visible()) else {
                return;
            };
            let backdrop = self.backdrop.borrow();
            if let (Some((source, paint)), Some(b)) = (&*backdrop, child.compute_bounds(&*o))
                && let Some(at) = o.compute_point(source, &b.top_left())
            {
                const BLUR: f32 = 24.0;
                let r = b.height() / 2.0;
                let corner = graphene::Size::new(r, r);
                s.push_rounded_clip(&gsk::RoundedRect::new(b, corner, corner, corner, corner));
                s.push_blur(BLUR as f64);
                // Only the strip the blur reads, not the whole page.
                s.push_clip(&b.inset_r(-2.0 * BLUR, -2.0 * BLUR));
                s.save();
                s.translate(&graphene::Point::new(b.x() - at.x(), b.y() - at.y()));
                paint.snapshot(s, source.width() as f64, source.height() as f64);
                s.restore();
                s.pop();
                s.pop();
                s.pop();
            }
            o.snapshot_child(&child, s);
        }
    }
}

glib::wrapper! {
    /// Its child over a blur of `backdrop`, the widget it floats above.
    pub struct Glass(ObjectSubclass<glass_imp::Glass>)
        @extends gtk::Widget,
        @implements gtk::Accessible, gtk::Buildable, gtk::ConstraintTarget;
}

/// `child` as frosted glass over `backdrop`, which must not contain it (it is drawn into it).
pub fn glass(child: &impl IsA<gtk::Widget>, backdrop: &impl IsA<gtk::Widget>) -> Glass {
    let g: Glass = glib::Object::new();
    // Its CSS background is the opaque base the blur sits on: pages draw no background of
    // their own, so a blur of them alone would let the sharp page show through.
    g.add_css_class("glass");
    g.set_valign(child.valign());
    g.set_halign(child.halign());
    child.set_parent(&g);
    let paint = gtk::WidgetPaintable::new(Some(backdrop));
    let weak = g.downgrade();
    paint.connect_invalidate_contents(move |_| {
        if let Some(g) = weak.upgrade() {
            g.queue_draw();
        }
    });
    // The child shows and hides itself; the glass follows.
    let weak = g.downgrade();
    child.connect_visible_notify(move |_| {
        if let Some(g) = weak.upgrade() {
            g.queue_resize();
        }
    });
    *g.imp().backdrop.borrow_mut() = Some((backdrop.clone().upcast(), paint));
    g
}

pub fn fade_right(child: &impl IsA<gtk::Widget>) -> FadeRight {
    let f: FadeRight = glib::Object::new();
    child.set_parent(&f);
    f
}

pub fn square(child: &impl IsA<gtk::Widget>) -> Square {
    let f: Square = glib::Object::new();
    child.set_parent(&f);
    f
}

/// Shows a message at the bottom of the window.
pub fn toast(w: &impl IsA<gtk::Widget>, text: &str) {
    if let Some(o) = w
        .ancestor(adw::ToastOverlay::static_type())
        .and_downcast::<adw::ToastOverlay>()
    {
        o.add_toast(adw::Toast::new(text));
    } else {
        eprintln!("{text}");
    }
}

/// A toast with an action button, such as 「在「檔案」中顯示」.
pub fn toast_with(w: &impl IsA<gtk::Widget>, text: &str, button: &str, act: impl Fn() + 'static) {
    let Some(o) = w
        .ancestor(adw::ToastOverlay::static_type())
        .and_downcast::<adw::ToastOverlay>()
    else {
        return;
    };
    let t = adw::Toast::builder()
        .title(text)
        .button_label(button)
        .build();
    t.connect_button_clicked(move |_| act());
    o.add_toast(t);
}

pub fn label(text: &str, classes: &[&str]) -> gtk::Label {
    let l = gtk::Label::builder()
        .label(text)
        .xalign(0.0)
        .ellipsize(gtk::pango::EllipsizeMode::End)
        .build();
    for c in classes {
        l.add_css_class(c);
    }
    l
}

pub fn vbox(spacing: i32) -> gtk::Box {
    gtk::Box::new(gtk::Orientation::Vertical, spacing)
}

pub fn hbox(spacing: i32) -> gtk::Box {
    gtk::Box::new(gtk::Orientation::Horizontal, spacing)
}

pub fn clear(b: &gtk::Box) {
    while let Some(c) = b.first_child() {
        b.remove(&c);
    }
}

pub fn icon_button(icon: &str, tooltip: &str) -> gtk::Button {
    let b = gtk::Button::from_icon_name(icon);
    b.set_tooltip_text(Some(tooltip));
    b.add_css_class("flat");
    b.update_property(&[gtk::accessible::Property::Label(tooltip)]);
    b
}

/// A button with an icon and a label, as libadwaita draws one.
pub fn content_button(icon: &str, text: &str) -> gtk::Button {
    let b = gtk::Button::new();
    b.set_child(Some(
        &adw::ButtonContent::builder()
            .icon_name(icon)
            .label(text)
            .build(),
    ));
    b
}

/// Asks before a destructive action; `go` runs only on the confirming answer.
pub fn confirm(
    parent: &impl IsA<gtk::Widget>,
    heading: &str,
    body: &str,
    action: &str,
    go: impl Fn() + 'static,
) {
    let d = adw::AlertDialog::new(Some(heading), (!body.is_empty()).then_some(body));
    d.add_responses(&[("cancel", "取消"), ("go", action)]);
    d.set_response_appearance("go", adw::ResponseAppearance::Destructive);
    d.set_default_response(Some("cancel"));
    d.set_close_response("cancel");
    d.connect_response(None, move |_, r| {
        if r == "go" {
            go();
        }
    });
    d.present(Some(parent));
}

/// Asks for a name (new folder, new playlist, rename); `go` gets the trimmed text.
pub fn ask_name(
    parent: &impl IsA<gtk::Widget>,
    heading: &str,
    initial: &str,
    action: &str,
    go: impl Fn(String) + 'static,
) {
    let d = adw::AlertDialog::new(Some(heading), None);
    let entry = gtk::Entry::builder()
        .text(initial)
        .activates_default(true)
        .build();
    d.set_extra_child(Some(&entry));
    d.add_responses(&[("cancel", "取消"), ("go", action)]);
    d.set_response_appearance("go", adw::ResponseAppearance::Suggested);
    d.set_default_response(Some("go"));
    d.set_close_response("cancel");
    let e = entry.clone();
    d.set_response_enabled("go", !initial.trim().is_empty());
    let dd = d.downgrade();
    entry.connect_changed(move |e| {
        if let Some(d) = dd.upgrade() {
            d.set_response_enabled("go", !e.text().trim().is_empty());
        }
    });
    d.connect_response(None, move |_, r| {
        if r == "go" {
            go(e.text().trim().to_string());
        }
    });
    d.present(Some(parent));
    entry.grab_focus();
}

/// A Listeners callback; false once its widget is gone.
type Listener = Box<dyn Fn() -> bool>;

/// Callbacks to run when shared state changes. Each returns false once its widget is gone.
#[derive(Default, Clone)]
pub struct Listeners(Rc<RefCell<Vec<Listener>>>);

impl Listeners {
    pub fn add(&self, f: impl Fn() -> bool + 'static) {
        self.0.borrow_mut().push(Box::new(f));
    }

    /// Adds a listener that lives as long as `w`.
    pub fn watch<W: IsA<glib::Object>>(&self, w: &W, f: impl Fn(&W) + 'static) {
        let weak = w.downgrade();
        self.add(move || match weak.upgrade() {
            Some(w) => {
                f(&w);
                true
            }
            None => false,
        });
    }

    pub fn emit(&self) {
        // Taken out while running, so a listener may add another without a double borrow.
        let list = std::mem::take(&mut *self.0.borrow_mut());
        let kept: Vec<_> = list.into_iter().filter(|f| f()).collect();
        let mut cur = self.0.borrow_mut();
        let added = std::mem::take(&mut *cur);
        *cur = kept;
        cur.extend(added);
    }
}

pub const CSS: &str = include_str!("style.css");
/// The app's own controls, kept as drawn under any user theme.
pub const OWN_CSS: &str = include_str!("own.css");
