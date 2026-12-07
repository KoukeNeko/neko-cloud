//! The pages, laid out as the Mac's: a 30pt title (with its count), 19pt section headings 34 above
//! and 12 below, cover grids 18 apart, and song tables.

use super::parts::*;
use super::*;

impl Music {
    pub fn page(&self, cx: &Cx) -> View {
        let body = match &self.route {
            Route::Home => self.home(cx),
            Route::Radio => self.radio(cx),
            Route::Albums => self.albums_page(cx),
            Route::Album(_) => self.album_page(cx),
            Route::Artists => self.artists_page(cx),
            Route::Artist(_) => self.artist_page(cx),
            Route::Songs(l) => self.songs_page(*l, cx),
            Route::Favorites => self.favorites_page(cx),
            Route::Playlists => self.playlists_page(cx),
            Route::Playlist(_) => self.playlist_page(cx),
            Route::Search => self.search_page(cx),
        };
        // Lists end above the floating player.
        let bottom = if self.current().is_some() { 96.0 } else { 40.0 };
        ScrollViewer::new().content(Border::new().padding(Thickness::new(PAGE, 0.0, PAGE, bottom)).content(body))
    }

    fn home(&self, cx: &Cx) -> View {
        let (n, w) = self.tiles();
        let mut parts: Vec<KeyedView> = vec![KeyedView::new("title", page_title(greeting(), None))];
        if self.summary.as_ref().is_some_and(|s| s.tracks == 0) {
            parts.push(KeyedView::new("empty", empty(t!("music.home.empty_title"), t!("music.home.empty_caption"))));
            return StackPanel::new().keyed_children(parts).into();
        }
        // Quick tiles: 喜好項目, 高解析度與無損, three playlists, then recently played albums.
        let solid = |bg: Color, s: &str, size: f64| -> View {
            Border::new().width(60.0).height(60.0).background(bg).content(bold(s, size).foreground(WHITE).horizontal_alignment(HorizontalAlignment::Center).vertical_alignment(VerticalAlignment::Center))
        };
        let mut quick: Vec<(String, View, String, Msg)> = vec![
            ("fav".into(), solid(TINTS[0], "♥", 24.0), t!("music.favorites.title").into(), Msg::Go(Route::Favorites)),
            ("hires".into(), solid(TINTS[1], "Hi-Res", 12.0), t!("music.hires.title").into(), Msg::Go(Route::Songs(List::HiRes))),
        ];
        for p in self.playlists.iter().take(3) {
            quick.push((format!("p{}", p.id), self.art(p.cover_id.as_deref(), 60.0, 0.0), p.name.clone(), Msg::Go(Route::Playlist(p.id.clone()))));
        }
        for t in unique_albums(&self.recent) {
            if quick.len() >= 8 {
                break;
            }
            quick.push((format!("a{}", t.album_id), self.art(t.cover_id(), 60.0, 0.0), t.album.clone(), Msg::Go(Route::Album(t.album_id.clone()))));
        }
        let cols = if self.page_width() >= 640.0 { 4 } else { 2 };
        let tiles: Vec<Tile> = quick
            .into_iter()
            .map(|(k, art, title, msg)| {
                let b = Button::new()
                    .horizontal_alignment(HorizontalAlignment::Stretch)
                    .horizontal_content_alignment(HorizontalAlignment::Stretch)
                    .height(60.0)
                    .automation_name(title.clone())
                    .on_click(cx.message(msg))
                    .content(pad(0.0, 0.0, 0.0, 0.0, Grid::new().columns([GridLength::Auto, GridLength::STAR]).children((
                        Border::new().corner_radius(CornerRadius::new(10.0, 0.0, 0.0, 10.0)).content(art),
                        semi(title, 13.0).grid_column(1).vertical_alignment(VerticalAlignment::Center).margin(Thickness::xy(12.0, 0.0)),
                    ))));
                (k, b)
            })
            .collect();
        parts.push(KeyedView::new("quick", self.grid_spaced(tiles, cols, 10.0)));

        if !self.mixes.is_empty() {
            parts.push(KeyedView::new("mh", section(t!("music.home.made_for_you"), None, cx)));
            let cards = self
                .mixes
                .iter()
                .enumerate()
                .take(n)
                .map(|(i, m)| {
                    let (kind, name, sub) = mix_text(m);
                    let tint = TINTS[[0, 2, 5, 3][i % 4]];
                    self.mix_card(format!("m{i}"), &kind, &name, sub, tint, m.tracks.first().and_then(|t| t.cover_id()), Msg::Play(Src::Mix(i), 0, false), w, cx)
                })
                .collect();
            parts.push(KeyedView::new("m", self.grid(cards, n)));
        }
        let recent = unique_albums(&self.recent);
        if !recent.is_empty() {
            parts.push(KeyedView::new("rh", section(t!("music.recent.title"), Some(Msg::Go(Route::Songs(List::Recent))), cx)));
            let cards = recent.iter().take(n).map(|t| self.album_card(&album_of(t), w, cx)).collect();
            parts.push(KeyedView::new("r", self.grid(cards, n)));
        }
        if !self.top.is_empty() {
            parts.push(KeyedView::new("th", section(t!("music.top.title"), Some(Msg::Go(Route::Songs(List::Top))), cx)));
            let cols = if self.page_width() >= 720.0 { 3 } else { 2 };
            let rows = self
                .top
                .iter()
                .take(9)
                .enumerate()
                .map(|(i, t)| {
                    let b = Button::new()
                        .horizontal_alignment(HorizontalAlignment::Stretch)
                        .horizontal_content_alignment(HorizontalAlignment::Stretch)
                        .resource_overrides(flat())
                        .automation_name(format!("{}，{}", t.title, t.artist))
                        .on_click(cx.message(Msg::Play(Src::Songs(List::Top), i, false)))
                        .content(pad(6.0, 5.0, 6.0, 5.0, Grid::new().columns([GridLength::Auto, GridLength::Pixel(22.0), GridLength::STAR]).column_spacing(10.0).children((
                            self.art(t.cover_id(), 36.0, 5.0),
                            dim((i + 1).to_string(), 13.0).grid_column(1).horizontal_alignment(HorizontalAlignment::Center).vertical_alignment(VerticalAlignment::Center),
                            StackPanel::new().grid_column(2).vertical_alignment(VerticalAlignment::Center).children((text(t.title.clone(), 13.0), dim(t.artist.clone(), 12.0))),
                        ))));
                    (format!("{i}-{}", t.id), b)
                })
                .collect();
            parts.push(KeyedView::new("t", self.grid_spaced(rows, cols, 4.0)));
        }
        let added = self.recently_added();
        if !added.is_empty() {
            parts.push(KeyedView::new("ah", section(t!("music.home.recently_added"), Some(Msg::Nav(Route::Albums)), cx)));
            let cards = added.iter().take(n).map(|a| self.album_card(a, w, cx)).collect();
            parts.push(KeyedView::new("a", self.grid(cards, n)));
        }
        StackPanel::new().keyed_children(parts).into()
    }

    /// Like grid, with `gap` both ways (quick tiles, 最常播放 rows).
    fn grid_spaced(&self, cards: Vec<Tile>, n: usize, gap: f64) -> View {
        let rows = cards.len().div_ceil(n);
        let kids: Vec<KeyedView> = cards.into_iter().enumerate().map(|(i, (k, v))| KeyedView::new(k, Border::new().grid_row((i / n) as i32).grid_column((i % n) as i32).content(v))).collect();
        Grid::new().columns(vec![GridLength::STAR; n]).rows(vec![GridLength::Auto; rows.max(1)]).column_spacing(gap).row_spacing(gap).keyed_children(kids)
    }

    fn radio(&self, cx: &Cx) -> View {
        let (n, w) = self.tiles();
        let mut parts = vec![KeyedView::new("title", page_title(t!("music.radio.title"), Some(t!("music.radio.caption").into())))];
        let stations: Vec<Tile> = self
            .stations()
            .into_iter()
            .enumerate()
            .map(|(i, a)| {
                self.mix_card(format!("s{}", a.id), t!("music.radio.kind_station"), &a.name, t!("music.radio.station_caption", name = a.name), TINTS[i % 6], a.cover_id.as_deref(), Msg::Play(Src::Station(a.id.clone()), 0, true), w, cx)
            })
            .collect();
        if !stations.is_empty() {
            parts.push(KeyedView::new("sh", section(t!("music.radio.stations"), None, cx)));
            parts.push(KeyedView::new("s", self.grid(stations, n)));
        }
        let genres: Vec<Tile> = self
            .genres()
            .into_iter()
            .enumerate()
            .map(|(i, (g, _))| {
                let cover = self.tracks.iter().find(|t| t.genre.trim().to_lowercase() == g).and_then(|t| t.cover_id());
                self.mix_card(format!("g-{g}"), t!("music.radio.kind_genre"), &g, t!("music.radio.genre_caption", genre = g), TINTS[(i + 1) % 6], cover, Msg::Play(Src::Genre(g.clone()), 0, true), w, cx)
            })
            .collect();
        if !genres.is_empty() {
            parts.push(KeyedView::new("gh", section(t!("music.radio.genres"), None, cx)));
            parts.push(KeyedView::new("g", self.grid(genres, n)));
        }
        let slots: Vec<Tile> = self
            .slots
            .iter()
            .enumerate()
            .map(|(i, (k, v))| self.mix_card(format!("t-{k}"), t!("music.radio.kind_slot"), slot_title(k), t!("music.radio.slot_caption").into(), TINTS[(i + 2) % 6], v.first().and_then(|t| t.cover_id()), Msg::Play(Src::Slot(i), 0, true), w, cx))
            .collect();
        if !slots.is_empty() {
            parts.push(KeyedView::new("th", section(t!("music.radio.slots"), None, cx)));
            parts.push(KeyedView::new("t", self.grid(slots, n)));
        }
        StackPanel::new().keyed_children(parts).into()
    }

    /// A drop-down that picks a format filter.
    fn format_menu(&self, cur: Format, on: fn(String) -> Msg, cx: &Cx) -> View {
        let items: Vec<MenuItem> = Format::ALL.into_iter().map(|f| MenuItem::item(format_title(f), format_title(f))).collect();
        DropDownButton::new().content(text(format_title(cur), 13.0)).menu(Menu::new(items, cx.callback(on)))
    }

    fn albums_page(&self, cx: &Cx) -> View {
        let (n, w) = self.tiles();
        let list = self.shown_albums();
        let sorts = [(AlbumSort::Added, t!("music.albums.sort_added")), (AlbumSort::Title, t!("music.albums.sort_title")), (AlbumSort::Artist, t!("music.albums.sort_artist")), (AlbumSort::Year, t!("music.albums.sort_year"))];
        let chips: Vec<KeyedView> = sorts.into_iter().map(|(s, l)| KeyedView::new(l, chip(l, self.album_sort == s, Msg::AlbumSort(s), cx))).collect();
        // As the Mac's: the format menu and the sort chips on the title's row.
        let right = StackPanel::new().orientation(Orientation::Horizontal).spacing(12.0).children((
            self.format_menu(self.album_format, Msg::AlbumFormat, cx),
            StackPanel::new().orientation(Orientation::Horizontal).spacing(6.0).vertical_alignment(VerticalAlignment::Center).keyed_children(chips),
        ));
        let cards = list.iter().take(self.limit).map(|a| self.album_card(a, w, cx)).collect();
        StackPanel::new()
            .children((title_bar(t!("music.albums.title"), Some(t!("music.n_albums", n = list.len())), right.into()), self.grid(cards, n), self.more(list.len(), cx)))
            .into()
    }

    /// The album and playlist header: art 232, then kind, title, a line under it, meta and buttons.
    fn detail_head(&self, art: View, kind: &str, title: &str, by: View, meta: String, buttons: View) -> View {
        let info = StackPanel::new().grid_column(1).vertical_alignment(VerticalAlignment::Bottom).children((
            bold(kind, 11.5).opacity(0.6),
            TextBlock::new().text(title.to_string()).font_size(34.0).font_weight(FontWeight::BOLD).text_wrapping(TextWrapping::Wrap).max_lines(2).margin(Thickness::new(0.0, 4.0, 0.0, 0.0)),
            by,
            dim(meta, 13.0).margin(Thickness::new(0.0, 6.0, 0.0, 0.0)),
            Border::new().margin(Thickness::new(0.0, 18.0, 0.0, 0.0)).content(buttons),
        ));
        Grid::new().columns([GridLength::Auto, GridLength::STAR]).column_spacing(28.0).margin(Thickness::new(0.0, 6.0, 0.0, 24.0)).children((art, info)).into()
    }

    fn album_page(&self, cx: &Cx) -> View {
        let Some(d) = &self.album else { return View::empty() };
        let a = &d.album;
        let (n, w) = self.tiles();
        let mut meta = vec![];
        if let Some(g) = main_genre(&d.tracks) {
            meta.push(d.tracks.iter().find(|t| t.genre.trim().to_lowercase() == g).map(|t| t.genre.trim().to_string()).unwrap_or(g));
        }
        if a.year > 0 {
            meta.push(a.year.to_string());
        }
        if let Some(t) = d.tracks.first() {
            meta.push(format_badge(&t.codec, t.bit_depth, t.sample_rate));
        }
        let artist = Button::new()
            .resource_overrides(flat())
            .on_click(cx.message(Msg::Go(Route::Artist(a.artist_id.clone()))))
            .content(pad(0.0, 2.0, 0.0, 2.0, text(a.artist.clone(), 19.0).foreground(accent())));
        let loved = !d.tracks.is_empty() && d.tracks.iter().all(|t| t.fav);
        let menu = Menu::new([MenuItem::item("next", t!("music.menu.play_next")), self.playlist_submenu()], cx.callback(|l: String| Msg::ListMenu(l, Src::Album)));
        let buttons = StackPanel::new().orientation(Orientation::Horizontal).spacing(10.0).children((
            action(G_PLAY, t!("music.play"), true, !d.tracks.is_empty(), Msg::Play(Src::Album, 0, false), cx),
            action(G_SHUFFLE, t!("music.shuffle"), false, !d.tracks.is_empty(), Msg::Play(Src::Album, 0, true), cx),
            tool(if loved { G_HEART_ON } else { G_HEART }, if loved { t!("music.menu.fav_remove") } else { t!("music.menu.fav_add") }, Some(loved), Msg::FavAll(Src::Album), cx),
            menu_tool(G_MORE, t!("music.menu.more"), menu),
        ));
        let head = self.detail_head(self.art(a.cover_id.as_deref(), 232.0, 12.0), t!("music.kind.album"), &a.title, artist, meta.join(t!("music.dot")), buttons);
        let opts = TableOpts { covers: false, artist: false, album: false, plays: true, track_numbers: true, byline: true, album_artist: a.artist.clone(), ..Default::default() };
        let mut foot = vec![];
        if let Some(r) = release(&a.released) {
            foot.push(r);
        }
        foot.push(t!("music.n_songs_length", n = d.tracks.len(), length = length(d.tracks.iter().map(|t| t.duration_ms).sum())));
        let mut parts = vec![
            KeyedView::new("head", head),
            KeyedView::new("table", self.table(&d.tracks, Src::Album, opts, cx)),
            KeyedView::new("foot", dim(foot.join("\n"), 12.0).text_trimming(TextTrimming::None).margin(Thickness::new(8.0, 16.0, 0.0, 0.0))),
        ];
        let more: Vec<Tile> = self.albums.iter().filter(|x| x.artist_id == a.artist_id && x.id != a.id).take(n).map(|x| self.album_card(x, w, cx)).collect();
        if !more.is_empty() {
            parts.push(KeyedView::new("mh", section(&t!("music.album.more_by", artist = a.artist), None, cx)));
            parts.push(KeyedView::new("m", self.grid(more, n)));
        }
        StackPanel::new().keyed_children(parts).into()
    }

    fn artists_page(&self, cx: &Cx) -> View {
        let (n, w) = self.tiles();
        let list = self.shown_artists();
        let bar = StackPanel::new().orientation(Orientation::Horizontal).spacing(8.0).margin(Thickness::new(0.0, 0.0, 0.0, 20.0)).children((
            chip(t!("music.artists.sort_name"), self.artist_sort == ArtistSort::Name, Msg::ArtistSort(ArtistSort::Name), cx),
            chip(t!("music.artists.sort_plays"), self.artist_sort == ArtistSort::Plays, Msg::ArtistSort(ArtistSort::Plays), cx),
        ));
        let cards = list.iter().take(self.limit).map(|a| self.artist_card(a, w, cx)).collect();
        StackPanel::new()
            .children((page_title(t!("music.artists.title"), Some(t!("music.n_artists", n = list.len()))), bar, self.grid(cards, n), self.more(list.len(), cx)))
            .into()
    }

    fn artist_page(&self, cx: &Cx) -> View {
        let Some(d) = &self.artist else { return View::empty() };
        let a = &d.artist;
        let (n, w) = self.tiles();
        let songs = self.artist_tracks();
        let white = |s: String, size: f64| text(s, size).foreground(WHITE);
        let picture: View = match a.cover_id.as_deref().and_then(|c| self.covers.get(c)) {
            Some(img) => Image::new().source_data(img.clone()).stretch(Stretch::UniformToFill).into(),
            None => View::empty(),
        };
        let hero = Grid::new().height(300.0).margin(Thickness::new(0.0, 6.0, 0.0, 0.0)).children((
            Border::new().corner_radius(CornerRadius::uniform(12.0)).background(TINTS[a.name.len() % 6]).content(picture),
            Border::new().corner_radius(CornerRadius::uniform(12.0)).background(Color::argb(120, 0, 0, 0)),
            StackPanel::new().vertical_alignment(VerticalAlignment::Bottom).margin(Thickness::new(28.0, 0.0, 28.0, 26.0)).children((
                white(a.name.clone(), 60.0).font_weight(FontWeight::BLACK),
                white(t!("music.n_songs_albums", songs = songs.len(), albums = d.albums.len()), 14.0).opacity(0.85),
                StackPanel::new().orientation(Orientation::Horizontal).spacing(10.0).margin(Thickness::new(0.0, 16.0, 0.0, 0.0)).children((
                    action(G_PLAY, t!("music.play"), true, !songs.is_empty(), Msg::Play(Src::Artist, 0, false), cx),
                    action(G_SHUFFLE, t!("music.shuffle"), false, !songs.is_empty(), Msg::Play(Src::Artist, 0, true), cx),
                    action(G_RADIO, t!("music.artist.station"), false, !songs.is_empty(), Msg::Play(Src::Station(a.id.clone()), 0, true), cx),
                )),
            )),
        ));
        let mut parts = vec![KeyedView::new("hero", hero)];
        if !songs.is_empty() {
            parts.push(KeyedView::new("th", section(t!("music.artist.top"), None, cx)));
            parts.push(KeyedView::new("t", self.table(&songs[..songs.len().min(5)], Src::Artist, TableOpts { artist: false, ..Default::default() }, cx)));
        }
        if !d.albums.is_empty() {
            parts.push(KeyedView::new("ah", section(t!("music.albums.title"), None, cx)));
            let cards = d.albums.iter().map(|x| self.album_card(x, w, cx)).collect();
            parts.push(KeyedView::new("a", self.grid(cards, n)));
        }
        if songs.len() > 5 {
            parts.push(KeyedView::new("sh", section(t!("music.artist.all_songs"), None, cx)));
            parts.push(KeyedView::new("s", self.table(&songs, Src::Artist, TableOpts { artist: false, ..Default::default() }, cx)));
        }
        let similar: Vec<Tile> = self.similar_artists().into_iter().take(n).map(|x| self.artist_card(x, w, cx)).collect();
        if !similar.is_empty() {
            parts.push(KeyedView::new("rh", section(t!("music.artist.similar"), None, cx)));
            parts.push(KeyedView::new("r", self.grid(similar, n)));
        }
        StackPanel::new().keyed_children(parts).into()
    }

    fn songs_page(&self, l: List, cx: &Cx) -> View {
        let list = self.song_list(l);
        let filterable = matches!(l, List::All | List::HiRes);
        // As the Mac's: no play buttons, the format menu on the title's row; a row click plays from there.
        let right = if filterable { self.format_menu(self.song_format, Msg::SongFormat, cx) } else { View::empty() };
        let opts = TableOpts { added: filterable, plays: true, sortable: filterable, ..Default::default() };
        StackPanel::new()
            .children((title_bar(list_title(l), (!list.is_empty()).then(|| t!("music.n_songs", n = list.len())), right), self.table(&list, Src::Songs(l), opts, cx)))
            .into()
    }

    fn favorites_page(&self, cx: &Cx) -> View {
        let list = self.resolve(&Src::Favorites);
        let title = page_title(t!("music.favorites.title"), (!list.is_empty()).then(|| t!("music.n_songs", n = list.len())));
        if list.is_empty() {
            return StackPanel::new().children((title, empty(t!("music.favorites.empty_title"), t!("music.favorites.empty_caption")))).into();
        }
        let bar = StackPanel::new().orientation(Orientation::Horizontal).spacing(10.0).margin(Thickness::new(0.0, 0.0, 0.0, 16.0)).children((
            action(G_PLAY, t!("music.play"), true, true, Msg::Play(Src::Favorites, 0, false), cx),
            action(G_SHUFFLE, t!("music.shuffle"), false, true, Msg::Play(Src::Favorites, 0, true), cx),
        ));
        StackPanel::new().children((title, bar, self.table(&list, Src::Favorites, TableOpts { added: true, plays: true, ..Default::default() }, cx))).into()
    }

    fn playlists_page(&self, cx: &Cx) -> View {
        let (n, w) = self.tiles();
        let new = Border::new()
            .width(w)
            .height(w)
            .corner_radius(CornerRadius::uniform(10.0))
            .background(faint())
            .border_thickness(Thickness::uniform(1.0))
            .border_brush(if theme().1 { Color::argb(46, 255, 255, 255) } else { Color::argb(46, 0, 0, 0) })
            .content(icon("\u{E710}").horizontal_alignment(HorizontalAlignment::Center).vertical_alignment(VerticalAlignment::Center).opacity(0.6));
        let mut cards = vec![self.card(Card { key: "new".into(), art: new.into(), title: t!("music.playlist.new").into(), sub: String::new(), center: false, msg: Msg::Ask(Dialog::NewPlaylist(vec![])) }, w, cx)];
        cards.extend(self.playlists.iter().map(|p| {
            self.card(Card { key: p.id.clone(), art: self.art(p.cover_id.as_deref(), w, 10.0), title: p.name.clone(), sub: t!("music.n_songs", n = p.tracks), center: false, msg: Msg::Go(Route::Playlist(p.id.clone())) }, w, cx)
        }));
        let count = (!self.playlists.is_empty()).then(|| t!("music.n_playlists", n = self.playlists.len()));
        // As on the Mac: the empty state carries the one way to make a playlist; the "new" card joins the grid once there is one.
        let body = if self.playlists.is_empty() {
            KeyedView::new(
                "empty",
                StackPanel::new().spacing(16.0).children((
                    empty(t!("music.playlists.empty_title"), t!("music.playlists.empty_caption")),
                    Button::new().horizontal_alignment(HorizontalAlignment::Center).on_click(cx.message(Msg::Ask(Dialog::NewPlaylist(vec![])))).content(t!("music.playlist.new")),
                )),
            )
        } else {
            KeyedView::new("grid", self.grid(cards, n))
        };
        let parts = vec![KeyedView::new("title", page_title(t!("music.playlists.title"), count)), body];
        StackPanel::new().keyed_children(parts).into()
    }

    fn playlist_page(&self, cx: &Cx) -> View {
        let Some(d) = &self.playlist else { return View::empty() };
        let p = &d.playlist;
        let mut meta = vec![t!("music.n_songs", n = d.tracks.len())];
        if !d.tracks.is_empty() {
            meta.push(length(d.tracks.iter().map(|t| t.duration_ms).sum()));
        }
        if let Some(date) = p.updated_at.get(..10).filter(|s| s.len() == 10) {
            meta.push(t!("music.playlist.updated", date = added(date)));
        }
        let menu = Menu::new(
            [
                MenuItem::item("next", t!("music.menu.play_next")),
                MenuItem::separator("s"),
                MenuItem::item("rename", t!("music.playlist.rename")),
                MenuItem::item("delete", t!("music.playlist.delete")),
            ],
            cx.callback(|l: String| Msg::ListMenu(l, Src::Playlist)),
        );
        let buttons = StackPanel::new().orientation(Orientation::Horizontal).spacing(10.0).children((
            action(G_PLAY, t!("music.play"), true, !d.tracks.is_empty(), Msg::Play(Src::Playlist, 0, false), cx),
            action(G_SHUFFLE, t!("music.shuffle"), false, !d.tracks.is_empty(), Msg::Play(Src::Playlist, 0, true), cx),
            menu_tool(G_MORE, t!("music.menu.more"), menu),
        ));
        let cover = p.cover_id.as_deref().or_else(|| d.tracks.iter().find_map(|t| t.cover_id()));
        let head = self.detail_head(self.art(cover, 232.0, 12.0), t!("music.kind.playlist"), &p.name, View::empty(), meta.join(t!("music.dot")), buttons);
        let mut parts = vec![KeyedView::new("head", head)];
        if d.tracks.is_empty() {
            parts.push(KeyedView::new("empty", dim(t!("music.playlist.empty"), 13.0).margin(Thickness::new(0.0, 8.0, 0.0, 0.0))));
        } else {
            parts.push(KeyedView::new("table", self.table(&d.tracks, Src::Playlist, TableOpts { added: true, ..Default::default() }, cx)));
        }
        let recs = self.recs();
        if !recs.is_empty() {
            parts.push(KeyedView::new("rh", section(t!("music.playlist.recs"), None, cx)));
            parts.push(KeyedView::new("r", self.table(&recs, Src::Recs, TableOpts { add: Some(Msg::AddRec), ..Default::default() }, cx)));
        }
        StackPanel::new().keyed_children(parts).into()
    }

    fn search_page(&self, cx: &Cx) -> View {
        let (n, w) = self.tiles();
        let albums: Vec<Tile> = self.found_albums().into_iter().take(n).map(|a| self.album_card(a, w, cx)).collect();
        let artists: Vec<Tile> = self.found_artists().into_iter().take(n).map(|a| self.artist_card(a, w, cx)).collect();
        let mut parts = vec![KeyedView::new("title", page_title(&t!("music.search.title", q = self.query.trim()), None))];
        if self.search.is_empty() && albums.is_empty() && artists.is_empty() {
            parts.push(KeyedView::new("none", empty(t!("music.search.none_title"), t!("music.search.none_caption"))));
            return StackPanel::new().keyed_children(parts).into();
        }
        if let Some(best) = self.search.first() {
            let play = Button::new()
                .style(ButtonStyle::Accent)
                .resource_overrides(red_button())
                .width(44.0)
                .height(44.0)
                .margin(Thickness::new(0.0, 14.0, 0.0, 0.0))
                .automation_name(t!("music.play"))
                .on_click(cx.message(Msg::Play(Src::Search, 0, false)))
                .content(icon(G_PLAY));
            let card = Border::new()
                .corner_radius(CornerRadius::uniform(12.0))
                .background(ThemeBrush::CardBackground)
                .border_thickness(Thickness::uniform(1.0))
                .border_brush(ThemeBrush::CardStroke)
                .padding(Thickness::uniform(20.0))
                .content(StackPanel::new().children((
                    self.art(best.cover_id(), 96.0, 8.0),
                    bold(best.title.clone(), 22.0).margin(Thickness::new(0.0, 14.0, 0.0, 0.0)),
                    dim(t!("music.search.best_kind", artist = best.artist), 13.0),
                    play,
                )));
            let top = &self.search[..self.search.len().min(4)];
            let side = StackPanel::new().grid_column(1).children((
                bold(t!("music.col.song"), 19.0).margin(Thickness::new(0.0, 0.0, 0.0, 8.0)),
                self.table(top, Src::Search, TableOpts { album: false, ..Default::default() }, cx),
            ));
            parts.push(KeyedView::new("bh", bold(t!("music.search.best"), 19.0).margin(Thickness::new(0.0, 0.0, 0.0, 12.0))));
            parts.push(KeyedView::new(
                "best",
                Grid::new().columns([GridLength::Pixel(300.0), GridLength::STAR]).column_spacing(24.0).children((card, side)),
            ));
        }
        if !artists.is_empty() {
            parts.push(KeyedView::new("rh", section(t!("music.artists.title"), None, cx)));
            parts.push(KeyedView::new("r", self.grid(artists, n)));
        }
        if !albums.is_empty() {
            parts.push(KeyedView::new("ah", section(t!("music.albums.title"), None, cx)));
            parts.push(KeyedView::new("a", self.grid(albums, n)));
        }
        if self.search.len() > 4 {
            parts.push(KeyedView::new("sh", section(t!("music.col.song"), None, cx)));
            parts.push(KeyedView::new("s", self.table(&self.search, Src::Search, TableOpts::default(), cx)));
        }
        StackPanel::new().keyed_children(parts).into()
    }
}

/// The album a recently played song stands for.
fn album_of(t: &Track) -> Album {
    Album {
        id: t.album_id.clone(),
        title: t.album.clone(),
        artist: if t.album_artist.is_empty() { t.artist.clone() } else { t.album_artist.clone() },
        artist_id: t.artist_id.clone(),
        cover_id: t.cover_id().map(String::from),
        codec: t.codec.clone(),
        bit_depth: t.bit_depth,
        sample_rate: t.sample_rate,
        ..Default::default()
    }
}