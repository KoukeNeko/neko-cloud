//! The parts that move with the song, each with its own 250 ms clock so nothing else redraws:
//! the time and seek bar (Clock) and the lyrics (LyricsView).

use super::parts::{WHITE, dim, flat, mmss};
use super::Shared;
use crate::model::{Line, Lyrics, Reading};
use std::rc::Rc;
use windows_reactor::*;

const TICK_MS: u64 = 250;

fn tick<C: Component>(cx: &ComponentContext<C>, msg: fn() -> C::Message)
where
    C::Message: Send,
{
    cx.spawn_background(move |_| {
        std::thread::sleep(std::time::Duration::from_millis(TICK_MS));
        msg()
    });
}

// ---------------- clock: time and seek bar ----------------

#[derive(Clone)]
pub enum Ev {
    Ended,
    Next,
    Prev,
    Playing(bool),
    Failed(String),
}

/// player, track id, duration in ms, events, A-B loop, and for a bare progress line its colour.
pub type ClockProps = (Shared, String, i64, Callback<Ev>, Option<(f64, Option<f64>)>, Option<Color>);

pub struct Clock {
    p: Shared,
    on: Callback<Ev>,
    ab: Option<(f64, Option<f64>)>,
    pos: f64,
    dur: f64,
    playing: bool,
}

#[derive(Clone)]
pub enum ClockMsg {
    Tick,
    Seek(f64),
}

impl Component for Clock {
    type Input = ClockProps;
    type Message = ClockMsg;

    fn create(p: &ClockProps, cx: &ComponentContext<Self>) -> Self {
        tick(cx, || ClockMsg::Tick);
        Clock { p: p.0.clone(), on: p.3.clone(), ab: p.4, pos: 0.0, dur: p.2 as f64 / 1000.0, playing: false }
    }

    fn input_changed(&mut self, p: &ClockProps, _: &ComponentContext<Self>) {
        self.p = p.0.clone();
        self.on = p.3.clone();
        self.ab = p.4;
        self.dur = p.2 as f64 / 1000.0;
    }

    fn update(&mut self, msg: ClockMsg, cx: &ComponentContext<Self>) {
        let pl = &self.p.0;
        match msg {
            ClockMsg::Tick => {
                tick(cx, || ClockMsg::Tick);
                self.pos = pl.position();
                let d = pl.duration();
                if d > 0.0 {
                    self.dur = d;
                }
                if let Some((a, Some(b))) = self.ab {
                    if self.pos >= b {
                        pl.seek(a);
                        self.pos = a;
                    }
                }
                let playing = pl.is_playing();
                if playing != self.playing {
                    self.playing = playing;
                    let _ = self.on.call(Ev::Playing(playing));
                }
                if let Some(e) = pl.take_error() {
                    let _ = self.on.call(Ev::Failed(e));
                }
                match pl.take_command() {
                    1 => _ = self.on.call(Ev::Next),
                    -1 => _ = self.on.call(Ev::Prev),
                    _ => {}
                }
                if pl.take_ended() {
                    let _ = self.on.call(Ev::Ended);
                }
            }
            // The bar also reports the value set from the clock; only a real drag moves this far.
            ClockMsg::Seek(v) => {
                if (v - self.pos).abs() > 1.0 {
                    pl.seek(v);
                    self.pos = v;
                }
            }
        }
    }

    fn view(&self, p: &ClockProps, cx: &mut ViewContext<Self>) -> View {
        let dur = self.dur.max(1.0);
        if let Some(c) = p.5 {
            // As the Mac's: a faint track and a filled part, 3 high (ProgressBar can't take a colour).
            let done = self.pos.clamp(0.0, dur);
            let line = Grid::new()
                .height(3.0)
                .vertical_alignment(VerticalAlignment::Center)
                .columns([GridLength::Star(done.max(0.001)), GridLength::Star((dur - done).max(0.001))])
                .children((
                    Border::new().grid_column_span(2).corner_radius(CornerRadius::uniform(1.5)).background(c).opacity(0.22),
                    Border::new().corner_radius(CornerRadius::uniform(1.5)).background(c).opacity(0.7),
                ));
            // Seeks where it is clicked, as the Mac's. The line can't report its width, so it is cut
            // into N clear strips that each seek to their middle.
            const N: usize = 80;
            let hits: Vec<KeyedView> = (0..N)
                .map(|i| {
                    let to = (i as f64 + 0.5) / N as f64 * dur;
                    KeyedView::new(i.to_string(), Border::new().grid_column(i as i32).background(Color::transparent()).on_pointer_pressed(cx.callback(move |_: PointerEventInfo| ClockMsg::Seek(to))))
                })
                .collect();
            // 11 tall to hit, laid out as 3.
            return Grid::new()
                .height(11.0)
                .margin(Thickness::new(0.0, -4.0, 0.0, -4.0))
                .children((line, Grid::new().columns(vec![GridLength::STAR; N]).keyed_children(hits)))
                .into();
        }
        Grid::new()
            .columns([GridLength::Pixel(44.0), GridLength::STAR, GridLength::Pixel(44.0)])
            .column_spacing(10.0)
            .children((
                dim(mmss(self.pos), 12.0).vertical_alignment(VerticalAlignment::Center).horizontal_alignment(HorizontalAlignment::Right),
                Slider::new().grid_column(1).minimum(0.0).maximum(dur).value(self.pos.min(dur)).on_value_changed(cx.callback(ClockMsg::Seek)),
                dim(mmss(self.dur), 12.0).grid_column(2).vertical_alignment(VerticalAlignment::Center),
            ))
            .into()
    }
}

// ---------------- lyrics ----------------

#[derive(Clone, Copy, PartialEq)]
pub enum LyricsMode {
    /// Six lines on the 正在播放 card.
    Card,
    /// The 歌詞 tab, white on its dark backdrop.
    Panel,
    /// Full-screen lyrics.
    Full,
}

/// player, (versions, the one picked), loading, mode, reading, show translations.
pub type LyricsProps = (Shared, Option<(Rc<Vec<Lyrics>>, usize)>, bool, LyricsMode, Reading, bool);

pub struct LyricsView {
    props: LyricsProps,
    cur: Option<usize>,
}

#[derive(Clone)]
pub enum LyricsMsg {
    Tick,
    SeekTo(f64),
}

impl LyricsView {
    fn lyrics(&self) -> Option<&Lyrics> {
        self.props.1.as_ref().and_then(|(v, i)| v.get(*i))
    }
}

impl Component for LyricsView {
    type Input = LyricsProps;
    type Message = LyricsMsg;

    fn create(p: &LyricsProps, cx: &ComponentContext<Self>) -> Self {
        tick(cx, || LyricsMsg::Tick);
        LyricsView { props: p.clone(), cur: None }
    }

    fn input_changed(&mut self, p: &LyricsProps, _: &ComponentContext<Self>) {
        self.props = p.clone();
    }

    fn update(&mut self, msg: LyricsMsg, cx: &ComponentContext<Self>) {
        match msg {
            LyricsMsg::Tick => {
                tick(cx, || LyricsMsg::Tick);
                let pos = self.props.0 .0.position();
                self.cur = self.lyrics().and_then(|l| l.current(pos + 0.2));
            }
            LyricsMsg::SeekTo(t) => self.props.0 .0.seek(t),
        }
    }

    fn view(&self, p: &LyricsProps, cx: &mut ViewContext<Self>) -> View {
        let (_, _, loading, mode, reading, show_tr) = p;
        let light = *mode != LyricsMode::Card; // white text on the dark backdrops
        let Some(l) = self.lyrics() else {
            let s = if *loading { t!("music.lyrics.loading") } else { t!("music.lyrics.none") };
            let mut tb = TextBlock::new().text(s).font_size(14.0).opacity(0.6);
            if light {
                tb = tb.foreground(WHITE);
            }
            return tb.horizontal_alignment(HorizontalAlignment::Center).vertical_alignment(VerticalAlignment::Center).margin(Thickness::uniform(24.0)).into();
        };
        // (current line size, other lines' size, their opacity, gap, lines shown, lines above the sung one)
        let (big, small, faded, gap, shown, above) = match mode {
            LyricsMode::Card => (15.0, 15.0, 0.45, 6.0, 6, 1),
            LyricsMode::Panel => (22.0, 22.0, 0.4, 14.0, 9, 2),
            LyricsMode::Full => (40.0, 28.0, 0.34, 22.0, 7, 2),
        };
        let max_w = match mode {
            LyricsMode::Card => 270.0,
            LyricsMode::Panel => 280.0,
            LyricsMode::Full => 640.0,
        };
        let paint = |tb: TextBlock| if light { tb.foreground(WHITE) } else { tb };
        let line = |i: usize, x: &Line| -> KeyedView {
            let on = self.cur == Some(i) || !l.synced;
            let size = if on { big } else { small };
            let mut parts: Vec<KeyedView> = vec![];
            let kana = *reading != Reading::Off && !x.kana.is_empty();
            let ruby_fits = kana && !x.ruby.is_empty() && (x.text.chars().count() as f64) * size * 1.05 < max_w;
            if ruby_fits {
                // Each kanji run with its reading 10 above it.
                let runs: Vec<KeyedView> = x
                    .ruby
                    .iter()
                    .enumerate()
                    .map(|(j, r)| {
                        let top = paint(TextBlock::new().text(if r.kana.is_empty() { " ".to_string() } else { reading.text(&r.kana) }).font_size(10.0).opacity(0.75)).horizontal_alignment(HorizontalAlignment::Center);
                        let body = paint(TextBlock::new().text(r.text.clone()).font_size(size).font_weight(FontWeight::BLACK));
                        KeyedView::new(j.to_string(), StackPanel::new().children((top, body)))
                    })
                    .collect();
                parts.push(KeyedView::new("r", StackPanel::new().orientation(Orientation::Horizontal).keyed_children(runs)));
            } else {
                if kana {
                    parts.push(KeyedView::new("k", paint(TextBlock::new().text(reading.text(&x.kana)).font_size(size * 0.5).opacity(0.75).text_wrapping(TextWrapping::Wrap))));
                }
                let s = if x.text.is_empty() { "♪".to_string() } else { x.text.clone() };
                parts.push(KeyedView::new("t", paint(TextBlock::new().text(s).font_size(size).font_weight(FontWeight::BLACK).text_wrapping(TextWrapping::Wrap))));
            }
            if *show_tr && !x.translation.is_empty() {
                parts.push(KeyedView::new("tr", paint(TextBlock::new().text(x.translation.clone()).font_size(if *mode == LyricsMode::Full { 18.0 } else { 13.0 }).opacity(0.8).text_wrapping(TextWrapping::Wrap))));
            }
            let body = StackPanel::new().opacity(if on { 1.0 } else { faded }).keyed_children(parts);
            let v: View = match x.time {
                Some(t) if *mode != LyricsMode::Card => Button::new()
                    .horizontal_alignment(HorizontalAlignment::Stretch)
                    .horizontal_content_alignment(HorizontalAlignment::Left)
                    .resource_overrides(flat())
                    .on_click(cx.message(LyricsMsg::SeekTo(t)))
                    .content(body),
                _ => Border::new().padding(Thickness::xy(if *mode == LyricsMode::Card { 0.0 } else { 10.0 }, 4.0)).content(body),
            };
            KeyedView::new(i.to_string(), Border::new().margin(Thickness::new(0.0, 0.0, 0.0, gap - 8.0_f64.min(gap))).content(v))
        };
        let pad = match mode {
            LyricsMode::Card => Thickness::new(0.0, 8.0, 0.0, 0.0),
            LyricsMode::Panel => Thickness::new(8.0, 24.0, 8.0, 8.0),
            LyricsMode::Full => Thickness::new(0.0, 40.0, 0.0, 0.0),
        };
        if l.synced || *mode == LyricsMode::Card {
            // The sung line sits near the top; a window of lines scrolls past it.
            let cur = self.cur.unwrap_or(0);
            let from = cur.saturating_sub(above);
            let rows: Vec<KeyedView> = l.lines.iter().enumerate().skip(from).take(shown).map(|(i, x)| line(i, x)).collect();
            StackPanel::new().margin(pad).keyed_children(rows).into()
        } else {
            let rows: Vec<KeyedView> = l.lines.iter().enumerate().map(|(i, x)| line(i, x)).collect();
            ScrollViewer::new().content(StackPanel::new().margin(pad).keyed_children(rows)).into()
        }
    }
}