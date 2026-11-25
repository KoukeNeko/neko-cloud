//! Photos: month-grouped timeline, albums, and a full-size viewer.

use crate::api::{self, Album, AlbumDetail, Asset, R, Session, Timeline};
use std::collections::{HashMap, VecDeque};
use windows_reactor::*;

const TILE: f64 = 164.0;
const THUMB_BATCH: usize = 24;

pub struct PhotosPage {
    s: Session,
    tab: Tab,
    assets: Vec<Asset>,
    next: String,
    loading: bool,
    error: Option<String>,
    thumbs: HashMap<String, EncodedImage>,
    pending: VecDeque<String>,
    fetching: bool,
    albums: Vec<Album>,
    album: Option<(String, String)>, // (id, name) when one album is open
    new_album: String,
    viewer: Option<Asset>,
    original: Option<EncodedImage>,
    pick_album: Option<usize>,
    notice: Option<String>,
}

#[derive(Clone, Copy, PartialEq)]
enum Tab {
    All,
    Albums,
}

#[derive(Clone)]
pub enum Msg {
    Tab(String),
    Timeline(R<Timeline>),
    LoadMore,
    Thumbs(Vec<(String, Vec<u8>)>),
    Albums(R<Vec<Album>>),
    OpenAlbum(String, String),
    Album(R<AlbumDetail>),
    NewAlbum(String),
    CreateAlbum,
    AlbumCreated(R<()>),
    Open(String),
    Original(String, R<Vec<u8>>),
    Close,
    PickAlbum(Option<usize>),
    AddToAlbum,
    Added(R<String>),
    PlayVideo,
    VideoReady(R<String>),
}

impl Component for PhotosPage {
    type Input = Session;
    type Message = Msg;

    fn create(s: &Session, cx: &ComponentContext<Self>) -> Self {
        let mut p = PhotosPage {
            s: s.clone(),
            tab: Tab::All,
            assets: vec![],
            next: String::new(),
            loading: false,
            error: None,
            thumbs: HashMap::new(),
            pending: VecDeque::new(),
            fetching: false,
            albums: vec![],
            album: None,
            new_album: String::new(),
            viewer: None,
            original: None,
            pick_album: None,
            notice: None,
        };
        p.load_timeline(s, cx, "");
        p.load_albums(s, cx);
        p
    }

    fn input_changed(&mut self, s: &Session, _: &ComponentContext<Self>) {
        self.s = s.clone();
    }

    fn update(&mut self, msg: Msg, cx: &ComponentContext<Self>) {
        let s = self.s.clone();
        match msg {
            Msg::Tab(t) => {
                self.tab = if t == "相簿" { Tab::Albums } else { Tab::All };
                self.album = None;
                if self.tab == Tab::All {
                    self.load_timeline(&s, cx, "");
                } else {
                    self.load_albums(&s, cx);
                }
            }
            Msg::Timeline(r) => {
                self.loading = false;
                match r {
                    Ok(t) => {
                        self.next = t.next;
                        self.assets.extend(t.assets);
                        self.queue_thumbs(&s, cx);
                    }
                    Err(e) => self.error = Some(e),
                }
            }
            Msg::LoadMore => {
                let next = self.next.clone();
                if !next.is_empty() && !self.loading {
                    self.load_timeline(&s, cx, &next);
                }
            }
            Msg::Thumbs(list) => {
                self.fetching = false;
                for (id, b) in list {
                    self.thumbs.insert(id, EncodedImage::new(b));
                }
                self.fetch_next_thumbs(&s, cx);
            }
            Msg::Albums(r) => match r {
                Ok(a) => {
                    self.albums = a;
                    self.queue_thumbs(&s, cx);
                }
                Err(e) => self.error = Some(e),
            },
            Msg::OpenAlbum(id, name) => {
                self.album = Some((id.clone(), name));
                self.assets.clear();
                self.next.clear();
                self.loading = true;
                let s2 = s.clone();
                cx.spawn_background(move |_| Msg::Album(s2.get(&format!("/albums/{id}"), &[])));
            }
            Msg::Album(r) => {
                self.loading = false;
                match r {
                    Ok(a) => {
                        self.assets = a.assets;
                        self.queue_thumbs(&s, cx);
                    }
                    Err(e) => self.error = Some(e),
                }
            }
            Msg::NewAlbum(v) => self.new_album = v,
            Msg::CreateAlbum => {
                let name = self.new_album.trim().to_string();
                if name.is_empty() {
                    return;
                }
                self.new_album.clear();
                let s2 = s.clone();
                cx.spawn_background(move |_| Msg::AlbumCreated(s2.send("POST", "/albums", &[], Some(serde_json::json!({ "name": name })))));
            }
            Msg::AlbumCreated(r) => {
                if let Err(e) = r {
                    self.error = Some(e);
                }
                self.load_albums(&s, cx);
            }
            Msg::Open(id) => {
                self.viewer = self.assets.iter().find(|a| a.id == id).cloned();
                self.original = None;
                self.notice = None;
                if let Some(a) = &self.viewer {
                    if a.kind == "image" {
                        let s2 = s.clone();
                        cx.spawn_background(move |_| Msg::Original(id.clone(), s2.bytes(&format!("/photos/{id}/original"))));
                    }
                }
            }
            Msg::Original(id, r) => {
                if self.viewer.as_ref().is_some_and(|a| a.id == id) {
                    match r {
                        Ok(b) => self.original = Some(EncodedImage::new(b)),
                        Err(e) => self.notice = Some(e),
                    }
                }
            }
            Msg::Close => {
                self.viewer = None;
                self.original = None;
            }
            Msg::PickAlbum(i) => self.pick_album = i,
            Msg::AddToAlbum => {
                let (Some(a), Some(al)) = (&self.viewer, self.pick_album.and_then(|i| self.albums.get(i))) else { return };
                let (aid, alid, alname) = (a.id.clone(), al.id.clone(), al.name.clone());
                let s2 = s.clone();
                cx.spawn_background(move |_| {
                    Msg::Added(
                        s2.send("POST", &format!("/albums/{alid}/assets"), &[], Some(serde_json::json!({ "ids": [aid] })))
                            .map(|_| alname),
                    )
                });
            }
            Msg::Added(r) => {
                self.notice = Some(match r {
                    Ok(name) => format!("已加入「{name}」"),
                    Err(e) => e,
                });
                self.load_albums(&s, cx);
            }
            Msg::PlayVideo => {
                let Some(a) = self.viewer.clone() else { return };
                self.notice = Some("正在下載影片…".into());
                let s2 = s.clone();
                cx.spawn_background(move |_| {
                    let name = a.path.rsplit('/').next().unwrap_or("video.mp4").to_string();
                    let dest = std::env::temp_dir().join("NekoCloud").join(&name);
                    let _ = std::fs::create_dir_all(dest.parent().unwrap());
                    let r = s2.bytes(&format!("/photos/{}/original", a.id)).and_then(|b| std::fs::write(&dest, b).map_err(|e| e.to_string()));
                    Msg::VideoReady(r.map(|_| dest.to_string_lossy().into_owned()))
                });
            }
            Msg::VideoReady(r) => match r {
                Ok(path) => {
                    self.notice = None;
                    // explorer.exe opens a file with its default app.
                    let _ = std::process::Command::new("explorer.exe").arg(path).spawn();
                }
                Err(e) => self.notice = Some(e),
            },
        }
    }

    fn view(&self, _s: &Session, cx: &mut ViewContext<Self>) -> View {
        if let Some(a) = &self.viewer {
            return self.viewer_view(a, cx);
        }
        let header = Grid::new()
            .columns([GridLength::STAR, GridLength::Auto])
            .margin(Thickness::new(32.0, 24.0, 32.0, 8.0))
            .children((
                TextBlock::new()
                    .text(match &self.album {
                        Some((_, name)) => name.clone(),
                        None => "相片".into(),
                    })
                    .font_size(28.0)
                    .font_weight(FontWeight::SEMI_BOLD),
                SelectorBar::new()
                    .grid_column(1)
                    .on_selected_text_changed(cx.callback(|t: Option<String>| Msg::Tab(t.unwrap_or_default())))
                    .collection_slot(
                        SelectorBarSlot::Items,
                        [
                            KeyedView::new("all", SelectorBarItem::new().text("全部相片").is_selected(self.tab == Tab::All)),
                            KeyedView::new("albums", SelectorBarItem::new().text("相簿").is_selected(self.tab == Tab::Albums)),
                        ],
                    ),
            ));
        let error = InfoBar::new()
            .is_open(self.error.is_some())
            .severity(InfoBarSeverity::Error)
            .title("無法載入")
            .message(self.error.clone().unwrap_or_default())
            .margin(Thickness::new(32.0, 0.0, 32.0, 8.0));
        let body: View = if self.tab == Tab::Albums && self.album.is_none() { self.albums_view(cx) } else { self.grid_view(cx) };
        Grid::new()
            .rows([GridLength::Auto, GridLength::Auto, GridLength::STAR])
            .children((header, error.grid_row(1), ScrollViewer::new().grid_row(2).content(body)))
            .into()
    }
}

impl PhotosPage {
    fn load_timeline(&mut self, s: &Session, cx: &ComponentContext<Self>, cursor: &str) {
        if cursor.is_empty() {
            self.assets.clear();
        }
        self.loading = true;
        self.error = None;
        let (s2, c) = (s.clone(), cursor.to_string());
        cx.spawn_background(move |_| Msg::Timeline(s2.get("/photos/timeline", &[("cursor", &c), ("limit", "300")])));
    }

    fn load_albums(&mut self, s: &Session, cx: &ComponentContext<Self>) {
        let s2 = s.clone();
        cx.spawn_background(move |_| Msg::Albums(s2.get("/albums", &[])));
    }

    fn queue_thumbs(&mut self, s: &Session, cx: &ComponentContext<Self>) {
        let wanted = self
            .assets
            .iter()
            .filter(|a| a.thumb_ready)
            .map(|a| a.id.clone())
            .chain(self.albums.iter().filter_map(|a| a.cover_id.clone()));
        for id in wanted {
            if !self.thumbs.contains_key(&id) && !self.pending.contains(&id) {
                self.pending.push_back(id);
            }
        }
        self.fetch_next_thumbs(s, cx);
    }

    fn fetch_next_thumbs(&mut self, s: &Session, cx: &ComponentContext<Self>) {
        if self.fetching || self.pending.is_empty() {
            return;
        }
        self.fetching = true;
        let batch: Vec<String> = self.pending.drain(..self.pending.len().min(THUMB_BATCH)).collect();
        let s2 = s.clone();
        cx.spawn_background(move |_| {
            // A failed thumbnail just stays a placeholder tile.
            Msg::Thumbs(batch.into_iter().filter_map(|id| s2.bytes(&format!("/photos/{id}/thumb")).ok().map(|b| (id, b))).collect())
        });
    }

    fn tile(&self, a: &Asset, cx: &mut ViewContext<Self>) -> View {
        let pic: View = match self.thumbs.get(&a.id) {
            Some(img) => Image::new().source_data(img.clone()).stretch(Stretch::UniformToFill).into(),
            None => Border::new().background(ThemeBrush::CardBackground).into(),
        };
        let badge: View = if a.kind == "video" {
            let secs = a.duration_ms.unwrap_or(0) / 1000;
            Border::new()
                    .background(Color::argb(160, 0, 0, 0))
                    .corner_radius(CornerRadius::uniform(4.0))
                    .padding(Thickness::xy(6.0, 2.0))
                    .margin(Thickness::uniform(6.0))
                    .horizontal_alignment(HorizontalAlignment::Right)
                    .vertical_alignment(VerticalAlignment::Bottom)
                    .content(TextBlock::new().text(format!("▶ {}:{:02}", secs / 60, secs % 60)).foreground(Color::rgb(255, 255, 255)).font_size(12.0))
        } else {
            View::empty()
        };
        let id = a.id.clone();
        Button::new()
            .style(ButtonStyle::Subtle)
            .width(TILE - 4.0)
            .height(TILE - 4.0)
            .horizontal_content_alignment(HorizontalAlignment::Stretch)
            .vertical_content_alignment(VerticalAlignment::Stretch)
            .automation_name(a.path.rsplit('/').next().unwrap_or("相片").to_string())
            .on_click(cx.message(Msg::Open(id)))
            .content(Grid::new().children((pic, badge)))
    }

    fn grid_view(&self, cx: &mut ViewContext<Self>) -> View {
        if self.assets.is_empty() {
            let text = if self.loading {
                "正在載入相片…"
            } else if self.album.is_some() {
                "這本相簿還沒有相片。開啟一張相片，再選「加入相簿」。"
            } else {
                "還沒有相片。請管理員在 Web 管理介面新增儲存空間，或用「備份」上傳這台電腦的資料夾。"
            };
            return TextBlock::new().text(text).text_wrapping(TextWrapping::Wrap).margin(Thickness::new(32.0, 24.0, 32.0, 0.0)).into();
        }
        // Group consecutive assets (already newest-first) by month.
        let mut sections: Vec<(String, Vec<&Asset>)> = vec![];
        for a in &self.assets {
            let m = api::month_of(a.taken_at.as_deref().unwrap_or(""));
            match sections.last_mut() {
                Some((k, v)) if *k == m => v.push(a),
                _ => sections.push((m, vec![a])),
            }
        }
        let mut children: Vec<KeyedView> = vec![];
        for (month, list) in sections {
            children.push(KeyedView::new(format!("h-{month}"), TextBlock::new().text(month.clone()).font_size(18.0).font_weight(FontWeight::SEMI_BOLD).margin(Thickness::new(0.0, 16.0, 0.0, 8.0))));
            let tiles: Vec<KeyedView> = list.iter().map(|a| KeyedView::new(a.id.clone(), self.tile(a, cx))).collect();
            children.push(KeyedView::new(
                format!("g-{month}"),
                VariableSizedWrapGrid::new().orientation(Orientation::Horizontal).item_width(TILE).item_height(TILE).keyed_children(tiles),
            ));
        }
        if !self.next.is_empty() {
            children.push(KeyedView::new(
                "more",
                Button::new().margin(Thickness::new(0.0, 16.0, 0.0, 0.0)).is_enabled(!self.loading).on_click(cx.message(Msg::LoadMore)).content("載入更早的相片"),
            ));
        }
        StackPanel::new().margin(Thickness::new(32.0, 0.0, 32.0, 32.0)).keyed_children(children)
    }

    fn albums_view(&self, cx: &mut ViewContext<Self>) -> View {
        let create = StackPanel::new().orientation(Orientation::Horizontal).spacing(8.0).margin(Thickness::new(0.0, 8.0, 0.0, 16.0)).children((
            TextBox::new().width(260.0).placeholder_text("新相簿名稱").text(self.new_album.clone()).on_text_changed(cx.callback(Msg::NewAlbum)),
            Button::new().is_enabled(!self.new_album.trim().is_empty()).on_click(cx.message(Msg::CreateAlbum)).content("建立相簿"),
        ));
        let cards: Vec<KeyedView> = self
            .albums
            .iter()
            .map(|al| {
                let cover: View = match al.cover_id.as_ref().and_then(|c| self.thumbs.get(c)) {
                    Some(img) => Image::new().source_data(img.clone()).stretch(Stretch::UniformToFill).height(150.0).into(),
                    None => Border::new().background(ThemeBrush::CardBackground).height(150.0).into(),
                };
                let card = Button::new()
                    .style(ButtonStyle::Subtle)
                    .width(196.0)
                    .horizontal_content_alignment(HorizontalAlignment::Stretch)
                    .on_click(cx.message(Msg::OpenAlbum(al.id.clone(), al.name.clone())))
                    .content(StackPanel::new().spacing(4.0).children((
                        cover,
                        TextBlock::new().text(al.name.clone()).font_weight(FontWeight::SEMI_BOLD).text_trimming(TextTrimming::CharacterEllipsis),
                        TextBlock::new().text(format!("{} 個項目", al.count)).opacity(0.68),
                    )));
                KeyedView::new(al.id.clone(), card)
            })
            .collect();
        let grid: View = if cards.is_empty() {
            TextBlock::new().text("還沒有相簿。取個名字建立第一本。").into()
        } else {
            VariableSizedWrapGrid::new().orientation(Orientation::Horizontal).item_width(206.0).item_height(220.0).keyed_children(cards)
        };
        StackPanel::new().margin(Thickness::new(32.0, 0.0, 32.0, 32.0)).children((create, grid)).into()
    }

    fn viewer_view(&self, a: &Asset, cx: &mut ViewContext<Self>) -> View {
        let name = a.path.rsplit('/').next().unwrap_or("").to_string();
        let when = a.taken_at.as_deref().map(api::fmt_time).unwrap_or_default();
        let bar = StackPanel::new().orientation(Orientation::Horizontal).spacing(12.0).margin(Thickness::new(16.0, 12.0, 16.0, 12.0)).children((
            Button::new().on_click(cx.message(Msg::Close)).content("← 返回"),
            StackPanel::new().vertical_alignment(VerticalAlignment::Center).children((
                TextBlock::new().text(name).font_weight(FontWeight::SEMI_BOLD),
                TextBlock::new().text(when).opacity(0.68).font_size(12.0),
            )),
            ComboBox::new()
                .width(200.0)
                .placeholder_text("選擇相簿")
                .items_source(self.albums.iter().map(|al| al.name.clone()))
                .selected_index(self.pick_album)
                .on_selection_changed(cx.callback(Msg::PickAlbum)),
            Button::new().is_enabled(self.pick_album.is_some()).on_click(cx.message(Msg::AddToAlbum)).content("加入相簿"),
            if a.kind == "video" {
                Button::new().style(ButtonStyle::Accent).on_click(cx.message(Msg::PlayVideo)).content("播放影片").into()
            } else {
                View::empty()
            },
            TextBlock::new().text(self.notice.clone().unwrap_or_default()).vertical_alignment(VerticalAlignment::Center),
        ));
        let big: View = match (&self.original, self.thumbs.get(&a.id)) {
            (Some(img), _) => Image::new().source_data(img.clone()).stretch(Stretch::Uniform).into(),
            (None, Some(img)) => Image::new().source_data(img.clone()).stretch(Stretch::Uniform).into(),
            _ => ProgressRing::new().is_indeterminate(true).width(48.0).height(48.0).into(),
        };
        Grid::new()
            .rows([GridLength::Auto, GridLength::STAR])
            .children((bar, Border::new().grid_row(1).margin(Thickness::new(16.0, 0.0, 16.0, 16.0)).content(big)))
            .into()
    }
}
