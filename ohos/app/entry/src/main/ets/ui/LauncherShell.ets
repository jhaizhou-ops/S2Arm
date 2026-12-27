// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
// 游戏库即首页（对齐 iOS ShellUI）：竖屏单列卡片 / 宽竖屏网格 / 横屏封面横排；
// 设置在顶栏齿轮，详情与设置走 Navigation。
import { C, R, L, M, Glass, IMMERSIVE } from './Theme';
import { Game, filterGames, sortGames } from './LibraryModel';
import { str } from './Strings';

const SORTS: string[] = ['recent', 'title', 'favorite'];
const SORT_LABELS: Resource[] = [$r('app.string.recent'), $r('app.string.sort_title'), $r('app.string.favorites')];

@Component
export struct LauncherShell {
  @Prop games: Game[] = [];
  @Prop selected: number = 0;
  @Prop ready: boolean = false;
  @Prop loading: boolean = false;
  @Prop message: string = '';
  @Prop crashTitle: string = '';
  @Prop lastGame: string = '';
  @Prop controller: string = '';
  @Prop displayValue: string = '';
  @Prop languageValue: string = '';
  @Prop badgeTexts: string[] = [];
  @Prop touchValue: string = '';
  @Prop version: string = '';
  filesDir: string = '';
  onSelect: (key: string) => void = () => {};
  onStart: () => void = () => {};
  onImport: () => void = () => {};
  onSettings: () => void = () => {};
  onDisplay: () => void = () => {};
  onLanguage: () => void = () => {};
  onControls: () => void = () => {};
  onDiagnostics: () => void = () => {};
  onFavorite: () => void = () => {};
  onExportSave: (key: string) => void = () => {};
  onImportSave: (key: string) => void = () => {};
  onDeleteGame: (key: string) => void = () => {};
  @State sortIndex: number = 0;
  @State query: string = '';
  @State pageWidth: number = 360;
  @State pageHeight: number = 720;
  @StorageProp('s2armTopAvoid') topAvoid: number = 0;
  @StorageProp('s2armBottomAvoid') bottomAvoid: number = 0;
  @StorageProp('s2armLeftAvoid') leftAvoid: number = 0;
  @StorageProp('s2armRightAvoid') rightAvoid: number = 0;
  private paths: NavPathStack = new NavPathStack();

  private current(): Game | undefined { return this.games[this.selected]; }
  private inset(): number { return this.pageWidth >= 600 ? 24 : 16; }
  private cover(game: Game): string { return 'file://' + this.filesDir + '/games/' + game.key + '/game/icon.jpg'; }
  // 横屏单层纵向滚动网格；竖屏够宽（平板、折叠屏展开）用网格；其余单列卡片。
  private isLandscape(): boolean { return this.pageWidth > this.pageHeight * 1.2; }
  private layout(): string {
    if (this.isLandscape()) return 'landscape';
    return this.pageWidth >= 600 ? 'grid' : 'column';
  }
  private landscapeCols(): number {
    const usable = Math.max(320, this.pageWidth - this.leftAvoid - this.rightAvoid - this.inset() * 2);
    return Math.max(4, Math.min(6, Math.floor((usable + 14) / 154)));
  }
  private landscapeRows(): Game[][] {
    const list: Game[] = this.shown();
    const cols: number = this.landscapeCols();
    const rows: Game[][] = [];
    for (let i = 0; i < list.length; i += cols) rows.push(list.slice(i, i + cols));
    return rows;
  }
  private padSlots(count: number): number[] {
    const slots: number[] = [];
    for (let i = 0; i < count; i++) slots.push(i);
    return slots;
  }
  private detailCoverSize(): number {
    return Math.max(104, Math.min(136, this.pageHeight - this.topAvoid - this.bottomAvoid - 210));
  }
  private detailSubtitle(game: Game): string {
    if (game.subtitle.length > 0 && game.subtitle !== game.title && game.subtitle !== str($r('app.string.imported_game'))) {
      return game.subtitle;
    }
    return '';
  }
  private detailMeta(game: Game): string {
    const parts: string[] = [];
    if (game.version.length > 0) parts.push('v' + game.version);
    if (game.titleId.length > 0) parts.push(game.titleId);
    return parts.join(' · ');
  }
  private shown(): Game[] { return sortGames(filterGames(this.games, this.query), SORTS[this.sortIndex]); }
  private open(game: Game): void {
    this.onSelect(game.key);
    this.paths.pushPath({ name: 'GameDetail' });
  }
  private startLabel(game: Game): string { return str(this.lastGame === game.key ? $r('app.string.continue') : $r('app.string.start')); }
  private startGameLabel(game: Game): Resource { return this.lastGame === game.key ? $r('app.string.resume_game') : $r('app.string.start_game'); }
  private columns(): string {
    const usable = this.pageWidth - this.inset() * 2 + 12;
    const count = Math.max(2, Math.min(6, Math.floor(usable / (L.gridMin + 12))));
    return Array.from<string>({ length: count }).fill('1fr').join(' ');
  }

  private hue(game: Game): string[] {
    const palettes: string[][] = [['#2B3A67', '#0F1426'], ['#1F4D45', '#0B1A17'], ['#5A2E46', '#1A0E16'],
      ['#4A3B1F', '#17120A'], ['#2E3F52', '#0D131A'], ['#3D2B5C', '#120D1C']];
    let h = 0;
    for (let i = 0; i < game.titleId.length; i++) h = (h * 31 + game.titleId.charCodeAt(i)) % 9973;
    return palettes[h % palettes.length];
  }
  @Builder artwork(game: Game) {
    Stack() {
      Column().width('100%').height('100%')
        .linearGradient({ angle: 135, colors: [[this.hue(game)[0], 0], [this.hue(game)[1], 1]] })
      Text(game.title.split(' ').filter((w: string) => w.length > 0).slice(0, 2)
        .map((w: string) => w.substring(0, 1).toUpperCase()).join(''))
        .fontSize(44).fontWeight(FontWeight.Bold).fontColor('#33FFFFFF')
      Image(this.cover(game)).width('100%').height('100%').objectFit(ImageFit.Cover)
        .draggable(false).accessibilityText(game.title)
    }.width('100%').height('100%').backgroundColor(C.elevated2).hitTestBehavior(HitTestMode.None)
  }

  @Builder cardMenu(game: Game) {
    Menu() {
      MenuItem({ content: $r('app.string.start_game') }).enabled(this.ready).onClick(() => { this.onSelect(game.key); this.onStart(); })
      MenuItem({ content: game.favorite ? $r('app.string.unfavorite') : $r('app.string.favorite') }).onClick(() => { this.onSelect(game.key); this.onFavorite(); })
      MenuItem({ content: $r('app.string.touch_layout') }).onClick(() => { this.onSelect(game.key); this.onControls(); })
      MenuItem({ content: $r('app.string.save_export') }).onClick(() => { this.onSelect(game.key); this.onExportSave(game.key); })
      MenuItem({ content: $r('app.string.save_import') }).onClick(() => { this.onSelect(game.key); this.onImportSave(game.key); })
      MenuItem({ content: $r('app.string.delete_game_keep_saves') }).onClick(() => { this.onSelect(game.key); this.onDeleteGame(game.key); })
    }
  }

  @Builder playPill(game: Game, id: string) {
    Row({ space: 6 }) {
      SymbolGlyph($r('sys.symbol.play_fill')).fontSize(16).fontColor([C.inverse])
      Text(this.startLabel(game)).fontSize(16).fontWeight(FontWeight.Medium).fontColor(C.inverse)
    }.id(id).height(L.cta).padding({ left: 20, right: 22 }).borderRadius(R.pill)
      .backgroundColor(this.ready ? C.primary : '#66F5F5F7')
      .onClick(() => { if (this.ready) { this.onSelect(game.key); this.onStart(); } })
      .accessibilityText(this.startLabel(game) + game.title).accessibilityGroup(true)
  }

  @Builder iconButton(symbol: Resource, label: Resource, id: string, action: () => void) {
    Stack() {
      SymbolGlyph(symbol).fontSize(20).fontColor([C.primary])
    }.id(id).width(L.target).height(L.target).borderRadius(R.pill)
      .backgroundColor(IMMERSIVE ? Color.Transparent : C.glassTint)
      .systemMaterial(Glass.chip)
      .onClick(action).accessibilityText(label)
  }

  @Builder ambient() {
    // 只模糊静态封面；游戏画面上不叠材质（§1.3.6-2）。
    Stack({ alignContent: Alignment.Top }) {
      if (this.current() !== undefined) {
        ForEach([this.current()!.key], (key: string) => {
          Image('file://' + this.filesDir + '/games/' + key + '/game/icon.jpg').width('100%').height('62%')
            .objectFit(ImageFit.Cover).blur(64).opacity(0.5)
            .transition(TransitionEffect.OPACITY.animation({ duration: M.slow, curve: Curve.Friction }))
        }, (key: string) => key)
      }
      Column().width('100%').height('100%')
        .linearGradient({ angle: 180, colors: [['#330B0B0F', 0.0], ['#CC0B0B0F', 0.42], [C.base, 0.62]] })
    }.width('100%').height('100%').backgroundColor(C.base).hitTestBehavior(HitTestMode.None)
  }

  @Builder header() {
    Row({ space: 8 }) {
      Text($r('app.string.library')).fontSize(28).fontWeight(FontWeight.Bold).fontColor(C.primary)
      Blank()
      this.iconButton($r('sys.symbol.folder_badge_plus'), $r('app.string.import_game'), 's2arm-import', this.onImport)
      this.iconButton($r('sys.symbol.gearshape'), $r('app.string.settings'), 's2arm-settings',
        () => { this.paths.pushPath({ name: 'Settings' }); })
    }.height(L.header).width('100%').padding({ left: this.inset(), right: this.inset() })
  }

  @Builder backBar(title: ResourceStr, id: string) {
    Row({ space: 8 }) {
      this.iconButton($r('sys.symbol.chevron_left'), $r('app.string.back'), id, () => { this.paths.pop(); })
      Text(title).fontSize(22).fontWeight(FontWeight.Bold).fontColor(C.primary)
    }.width('100%').height(L.header).padding({ left: this.inset() - 4 })
  }

  @Builder emptyState(title: ResourceStr, importable: boolean) {
    Column({ space: 20 }) {
      SymbolGlyph($r('sys.symbol.gamecontroller')).fontSize(56).fontColor([C.tertiary])
      Text(title).fontSize(18).fontWeight(FontWeight.Medium).fontColor(C.secondary)
      if (importable) {
        Text($r('app.string.import_game')).id('s2arm-import-first').fontSize(16).fontWeight(FontWeight.Medium).fontColor(C.inverse)
          .height(L.cta).padding({ left: 28, right: 28 }).borderRadius(R.pill).backgroundColor(C.primary)
          .onClick(this.onImport)
      } else {
        Text($r('app.string.clear_search')).fontSize(16).fontColor(C.primary).height(L.cta).padding({ left: 24, right: 24 })
          .borderRadius(R.pill).backgroundColor(C.elevated2).onClick(() => this.query = '')
      }
    }.width('100%').height(320).justifyContent(FlexAlign.Center)
  }

  @Builder skeleton() {
    Column({ space: 12 }) {
      ForEach([0, 1, 2], (i: number) => {
        Column().width('100%').height(L.card).borderRadius(R.lg).backgroundColor(C.elevated)
      }, (i: number) => i.toString())
    }.padding({ left: this.inset(), right: this.inset(), top: 8 })
  }

  // 竖屏单列：封面、名称、版本；当前选中的游戏右侧给开始/继续（其余游戏的设置要先读完才能启动），点卡片进详情。
  @Builder columnCard(game: Game) {
    Row({ space: 14 }) {
      Stack() { this.artwork(game) }.width(L.card - 24).height(L.card - 24).borderRadius(R.md).clip(true)
      Column({ space: 4 }) {
        Text(game.title).fontSize(17).fontWeight(FontWeight.Medium).fontColor(C.primary)
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        if (game.version.length > 0) Text(game.version).fontSize(13).fontColor(C.secondary).maxLines(1)
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      if (this.current()?.key === game.key) {
        this.playPill(game, 's2arm-start')
      } else {
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(16).fontColor([C.tertiary])
      }
    }.width('100%').height(L.card).padding({ left: 12, right: 12 }).borderRadius(R.lg)
      .backgroundColor(this.current()?.key === game.key ? C.elevated2 : C.elevated)
      .onClick(() => this.open(game)).bindContextMenu(this.cardMenu(game), ResponseType.LongPress)
      .focusable(true).accessibilityText(str($r('app.string.game_details_a11y'), game.title))
  }

  // 横屏单行紧凑顶栏。
  @Builder landscapeHeader() {
    Row({ space: 10 }) {
      Text($r('app.string.library')).fontSize(24).fontWeight(FontWeight.Bold).fontColor(C.primary)
      Search({ value: this.query, placeholder: $r('app.string.search') }).height(40).layoutWeight(1)
        .constraintSize({ maxWidth: 340 })
        .backgroundColor(C.elevated).fontColor(C.primary).placeholderColor(C.tertiary)
        .onChange((value: string) => this.query = value)
      Select(SORT_LABELS.map((label: Resource): SelectOption => ({ value: label })))
        .selected(this.sortIndex).value(SORT_LABELS[this.sortIndex])
        .font({ size: 13 }).fontColor(C.primary).backgroundColor(C.elevated).height(40).borderRadius(R.pill)
        .onSelect((index: number) => this.sortIndex = index)
      this.iconButton($r('sys.symbol.folder_badge_plus'), $r('app.string.import_game'), 's2arm-import', this.onImport)
      this.iconButton($r('sys.symbol.gearshape'), $r('app.string.settings'), 's2arm-settings',
        () => { this.paths.pushPath({ name: 'Settings' }); })
    }.height(48).width('100%')
  }

  // 横屏游戏库网格卡片。
  @Builder landscapeCard(game: Game) {
    Column({ space: 8 }) {
      Stack({ alignContent: Alignment.TopEnd }) {
        this.artwork(game)
        if (game.favorite) {
          SymbolGlyph($r('sys.symbol.star_fill')).fontSize(14).fontColor([C.primary]).margin(8)
        }
      }.width('100%').aspectRatio(1).borderRadius(R.lg).clip(true)
        .border({ width: 2, color: this.current()?.key === game.key ? C.primary : Color.Transparent })
      Text(game.title).fontSize(14).fontWeight(FontWeight.Medium).fontColor(C.primary)
        .maxLines(2).lineHeight(18).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
    }.layoutWeight(1)
      .onClick(() => this.open(game)).bindContextMenu(this.cardMenu(game), ResponseType.LongPress)
      .focusable(true).accessibilityText(str($r('app.string.game_details_a11y'), game.title))
  }

  // 横屏单层纵向滚动游戏库（无嵌套滚动容器，保证上滑流畅）。
  @Builder landscapeLibrary() {
    Scroll() {
      Column({ space: 12 }) {
        this.landscapeHeader()
        if (this.crashTitle.length > 0 && this.games.length > 0) {
          Row({ space: 8 }) {
            SymbolGlyph($r('sys.symbol.xmark')).fontSize(14).fontColor([C.error])
            Text($r('app.string.last_run_interrupted')).fontSize(14).fontColor(C.error)
            Blank()
            SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([C.tertiary])
          }.width('100%').height(40).padding({ left: 16, right: 12 }).borderRadius(R.lg)
            .backgroundColor('#1AFF453A').onClick(this.onDiagnostics)
        }
        if (this.message.length > 0) Text(this.message).fontColor(C.error).fontSize(13).maxLines(3)
        if (this.query.trim().length > 0) {
          Text($r('app.string.search_results', filterGames(this.games, this.query).length)).fontSize(13).fontColor(C.tertiary)
        }
        if (this.loading) this.skeleton()
        else if (filterGames(this.games, this.query).length === 0) {
          this.emptyState(this.games.length === 0 ? $r('app.string.no_games') : $r('app.string.no_matches'), this.games.length === 0)
        } else {
          Column({ space: 16 }) {
            ForEach(this.landscapeRows(), (row: Game[], rowIdx: number) => {
              Row({ space: 14 }) {
                ForEach(row, (game: Game) => {
                  this.landscapeCard(game)
                }, (game: Game) => game.key + (game.favorite ? '*' : '') + (this.current()?.key === game.key ? '#' : ''))
                if (row.length < this.landscapeCols()) {
                  ForEach(this.padSlots(this.landscapeCols() - row.length), (slot: number) => {
                    Column().layoutWeight(1)
                  }, (slot: number) => 'pad-' + rowIdx.toString() + '-' + slot.toString())
                }
              }.width('100%').alignItems(VerticalAlign.Top)
            }, (row: Game[], rowIdx: number) => 'row-' + rowIdx.toString() + '-' + this.landscapeCols().toString() + '-' +
              row.map((g: Game) => g.key + (g.favorite ? '*' : '') + (this.current()?.key === g.key ? '#' : '')).join(','))
          }.width('100%')
        }
      }.width('100%').padding({ left: this.inset(), right: this.inset(), top: 4, bottom: 28 + this.bottomAvoid })
        .alignItems(HorizontalAlign.Start)
    }.width('100%').height('100%').scrollable(ScrollDirection.Vertical).scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
      .padding({ top: this.topAvoid, left: this.leftAvoid, right: this.rightAvoid })
  }

  @Builder detailTag(text: string) {
    Text(text).fontSize(11).fontColor(C.secondary).height(24)
      .padding({ left: 8, right: 8 }).borderRadius(R.sm)
      .backgroundColor('#1AFFFFFF').border({ width: 1, color: C.glassStroke })
      .margin({ right: 6, bottom: 6 })
  }

  @Builder gridCard(game: Game) {
    Column({ space: 8 }) {
      Stack({ alignContent: Alignment.TopEnd }) {
        this.artwork(game)
        if (game.favorite) {
          SymbolGlyph($r('sys.symbol.star_fill')).fontSize(14).fontColor([C.primary]).margin(8)
        }
      }.width('100%').aspectRatio(1).borderRadius(R.lg).clip(true)
      Text(game.title).fontSize(14).fontColor(C.primary).maxLines(2).lineHeight(19)
        .textOverflow({ overflow: TextOverflow.Ellipsis }).height(38).width('100%')
    }.onClick(() => this.open(game)).bindContextMenu(this.cardMenu(game), ResponseType.LongPress)
      .focusable(true).accessibilityText(game.title)
  }

  @Builder library() {
    if (this.layout() === 'landscape') {
      this.landscapeLibrary()
    } else {
      Column({ space: 12 }) {
        this.header()
        Column({ space: 12 }) {
          if (this.crashTitle.length > 0 && this.games.length > 0) {
            Row({ space: 8 }) {
              SymbolGlyph($r('sys.symbol.xmark')).fontSize(14).fontColor([C.error])
              Text($r('app.string.last_run_interrupted')).fontSize(14).fontColor(C.error)
              Blank()
              SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([C.tertiary])
            }.width('100%').height(L.target).padding({ left: 16, right: 12 }).borderRadius(R.lg)
              .backgroundColor('#1AFF453A').onClick(this.onDiagnostics)
          }
          if (this.message.length > 0) Text(this.message).fontColor(C.error).fontSize(14).maxLines(3)
          Row({ space: 12 }) {
            Search({ value: this.query, placeholder: $r('app.string.search') }).height(44).layoutWeight(1)
              .backgroundColor(C.elevated).fontColor(C.primary).placeholderColor(C.tertiary)
              .onChange((value: string) => this.query = value)
            Select(SORT_LABELS.map((label: Resource): SelectOption => ({ value: label })))
              .selected(this.sortIndex).value(SORT_LABELS[this.sortIndex])
              .font({ size: 14 }).fontColor(C.primary).backgroundColor(C.elevated).height(44).borderRadius(R.pill)
              .onSelect((index: number) => this.sortIndex = index)
          }.width('100%')
          if (this.query.trim().length > 0) {
            Text($r('app.string.search_results', filterGames(this.games, this.query).length)).fontSize(13).fontColor(C.tertiary)
          }
        }.padding({ left: this.inset(), right: this.inset() }).alignItems(HorizontalAlign.Start)
        if (this.loading) this.skeleton()
        else if (filterGames(this.games, this.query).length === 0) {
          this.emptyState(this.games.length === 0 ? $r('app.string.no_games') : $r('app.string.no_matches'), this.games.length === 0)
        } else if (this.layout() === 'grid') {
          Grid() {
            ForEach(this.shown(), (game: Game) => {
              GridItem() { this.gridCard(game) }
            }, (game: Game) => game.key)
          }.columnsTemplate(this.columns()).columnsGap(12).rowsGap(20).layoutWeight(1)
            .padding({ left: this.inset(), right: this.inset(), bottom: 40 + this.bottomAvoid }).scrollBar(BarState.Off)
            .edgeEffect(EdgeEffect.Spring)
        } else {
          List({ space: 12 }) {
            ForEach(this.shown(), (game: Game) => {
              ListItem() { this.columnCard(game) }
            }, (game: Game) => game.key + (game.favorite ? '*' : ''))
          }.layoutWeight(1).width('100%').padding({ left: this.inset(), right: this.inset() })
            .contentEndOffset(40 + this.bottomAvoid).scrollBar(BarState.Off).edgeEffect(EdgeEffect.Spring)
        }
      }.width('100%').height('100%')
        .padding({ top: this.topAvoid, left: this.leftAvoid, right: this.rightAvoid })
    }
  }

  @Builder settingsRow(symbol: Resource, label: ResourceStr, value: string, id: string, callback: () => void) {
    Row({ space: 14 }) {
      SymbolGlyph(symbol).fontSize(20).fontColor([C.secondary])
      Text(label).fontSize(16).fontColor(C.primary)
      Blank()
      if (value.length > 0) Text(value).fontSize(14).fontColor(C.tertiary).maxLines(1)
      SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([C.tertiary])
    }.id(id).height(L.row).width('100%').padding({ left: 16, right: 14 }).onClick(callback)
  }

  @Builder settings() {
    Scroll() {
      Column({ space: 16 }) {
        this.backBar($r('app.string.settings'), 's2arm-settings-back')
        Column() {
          this.settingsRow($r('sys.symbol.gamecontroller'), $r('app.string.controls_feedback'),
            this.controller.length > 0 ? this.controller : str($r('app.string.touchscreen')), 's2arm-settings-input', this.onSettings)
          if (this.games.length > 0) {
            Divider().color(C.separator).margin({ left: 50 })
            this.settingsRow($r('sys.symbol.square_grid_2x2'), $r('app.string.touch_layout'), this.touchValue, 's2arm-settings-touch', this.onControls)
          }
        }.borderRadius(R.lg).backgroundColor(C.elevated).clip(true).margin({ left: this.inset(), right: this.inset() })
        if (this.games.length > 0) {
          Column() {
            this.settingsRow($r('sys.symbol.square_grid_2x2'), $r('app.string.display_settings'), this.displayValue, 's2arm-settings-display', this.onDisplay)
            Divider().color(C.separator).margin({ left: 50 })
            this.settingsRow($r('sys.symbol.gearshape'), $r('app.string.game_language'), this.languageValue, 's2arm-settings-language', this.onLanguage)
          }.borderRadius(R.lg).backgroundColor(C.elevated).clip(true).margin({ left: this.inset(), right: this.inset() })
        }
        Column() {
          this.settingsRow($r('sys.symbol.arrow_down_to_line'), $r('app.string.runtime_logs'), '', 's2arm-settings-diag', this.onDiagnostics)
        }.borderRadius(R.lg).backgroundColor(C.elevated).clip(true).margin({ left: this.inset(), right: this.inset() })
        if (this.version.length > 0) {
          Text(this.version).fontSize(12).fontColor(C.tertiary).width('100%').textAlign(TextAlign.Center)
            .margin({ top: 8 })
        }
      }.width('100%').padding({ bottom: 40 + this.bottomAvoid })
    }.height('100%').width('100%').align(Alignment.TopStart).scrollBar(BarState.Off)
      .padding({ top: this.topAvoid, left: this.leftAvoid, right: this.rightAvoid })
  }

  @Builder destination(name: string) {
    if (name === 'Settings') {
      NavDestination() { this.settings() }.hideTitleBar(true).backgroundColor(C.base)
    } else if (name === 'GameDetail' && this.current() !== undefined) {
      NavDestination() {
        Stack({ alignContent: Alignment.Top }) {
          Image(this.cover(this.current()!)).width('100%').height('70%').objectFit(ImageFit.Cover)
            .blur(64).opacity(0.5).hitTestBehavior(HitTestMode.None)
          Column().width('100%').height('100%').hitTestBehavior(HitTestMode.None)
            .linearGradient({ angle: 180, colors: [['#330B0B0F', 0.0], ['#CC0B0B0F', 0.45], [C.base, 0.7]] })
          Column() {
            Row() {
              this.iconButton($r('sys.symbol.chevron_left'), $r('app.string.back'), 's2arm-detail-back', () => { this.paths.pop(); })
            }.width('100%').height(this.isLandscape() ? 48 : L.header)
              .padding({ left: this.inset() - 4 + this.leftAvoid, right: this.inset() + this.rightAvoid })
            Scroll() {
              if (this.isLandscape()) {
                Column({ space: 14 }) {
                  Row({ space: 20 }) {
                    Stack() { this.artwork(this.current()!) }
                      .width(this.detailCoverSize()).height(this.detailCoverSize()).borderRadius(R.lg).clip(true)
                      .shadow({ radius: 20, color: '#66000000', offsetY: 8 })
                    Column({ space: 6 }) {
                      Text(this.current()!.title).fontSize(22).lineHeight(28).fontWeight(FontWeight.Bold)
                        .fontColor(C.primary).maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
                      if (this.detailSubtitle(this.current()!).length > 0) {
                        Text(this.detailSubtitle(this.current()!)).fontSize(13).fontColor(C.secondary)
                          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
                      }
                      if (this.detailMeta(this.current()!).length > 0) {
                        Text(this.detailMeta(this.current()!)).fontSize(12).fontColor(C.tertiary).maxLines(1)
                      }
                      Flex({ wrap: FlexWrap.Wrap }) {
                        ForEach(this.badgeTexts, (text: string) => {
                          this.detailTag(text)
                        }, (text: string, idx: number) => idx.toString() + '-' + text)
                        if (this.displayValue.length > 0) this.detailTag(this.displayValue)
                        if (this.languageValue.length > 0) this.detailTag(this.languageValue)
                      }.width('100%').margin({ top: 2 })
                      if (this.message.length > 0) Text(this.message).fontSize(12).fontColor(C.error).maxLines(2)
                    }.layoutWeight(1).alignItems(HorizontalAlign.Start)
                    Column({ space: 10 }) {
                      Row({ space: 8 }) {
                        SymbolGlyph($r('sys.symbol.play_fill')).fontSize(16).fontColor([C.inverse])
                        Text(this.startGameLabel(this.current()!)).fontSize(15).fontWeight(FontWeight.Medium)
                          .fontColor(C.inverse)
                      }.id('s2arm-detail-start').width(156).height(48).justifyContent(FlexAlign.Center)
                        .borderRadius(R.pill).backgroundColor(this.ready ? C.primary : '#66F5F5F7')
                        .onClick(() => { if (this.ready) this.onStart(); })
                      Row({ space: 6 }) {
                        SymbolGlyph(this.current()!.favorite ? $r('sys.symbol.star_fill') : $r('sys.symbol.star'))
                          .fontSize(16).fontColor([this.current()!.favorite ? C.primary : C.secondary])
                        Text(this.current()!.favorite ? $r('app.string.unfavorite') : $r('app.string.favorite'))
                          .fontSize(14).fontColor(C.primary)
                      }.id('s2arm-favorite').width(156).height(40).justifyContent(FlexAlign.Center)
                        .borderRadius(R.pill).backgroundColor(C.elevated2)
                        .border({ width: 1, color: C.glassStroke }).onClick(this.onFavorite)
                        .accessibilityText(this.current()!.favorite ? $r('app.string.unfavorite') : $r('app.string.favorite'))
                    }.alignItems(HorizontalAlign.End)
                  }.width('100%').padding(16).borderRadius(R.xl)
                    .backgroundColor('#B316161C').border({ width: 1, color: C.glassStroke })
                    .alignItems(VerticalAlign.Center)
                  Row({ space: 14 }) {
                    Column() {
                      this.settingsRow($r('sys.symbol.square_grid_2x2'), $r('app.string.touch_layout'), this.touchValue, 's2arm-detail-touch', this.onControls)
                      Divider().color(C.separator).margin({ left: 50 })
                      this.settingsRow($r('sys.symbol.square_grid_2x2'), $r('app.string.display_settings'), this.displayValue, 's2arm-detail-display', this.onDisplay)
                      Divider().color(C.separator).margin({ left: 50 })
                      this.settingsRow($r('sys.symbol.gearshape'), $r('app.string.game_language'), this.languageValue, 's2arm-detail-language', this.onLanguage)
                    }.layoutWeight(1).borderRadius(R.lg).backgroundColor(C.elevated).clip(true)
                    Column() {
                      this.settingsRow($r('sys.symbol.arrow_down_to_line'), $r('app.string.save_export'), '', 's2arm-detail-save-export', () => { this.onExportSave(this.current()!.key); })
                      Divider().color(C.separator).margin({ left: 50 })
                      this.settingsRow($r('sys.symbol.folder_badge_plus'), $r('app.string.save_import'), '', 's2arm-detail-save-import', () => { this.onImportSave(this.current()!.key); })
                      Divider().color(C.separator).margin({ left: 50 })
                      this.settingsRow($r('sys.symbol.xmark'), $r('app.string.delete_game_keep_saves'), '', 's2arm-detail-delete', () => { this.onDeleteGame(this.current()!.key); })
                    }.layoutWeight(1).borderRadius(R.lg).backgroundColor(C.elevated).clip(true)
                  }.width('100%').alignItems(VerticalAlign.Top)
                }.alignItems(HorizontalAlign.Start)
                  .padding({ left: this.inset() + this.leftAvoid, right: this.inset() + this.rightAvoid, top: 6, bottom: 28 + this.bottomAvoid })
                  .width('100%')
              } else {
                Column({ space: 20 }) {
                  Stack() { this.artwork(this.current()!) }
                    .width('100%').aspectRatio(16 / 9).constraintSize({ maxHeight: 380 }).borderRadius(R.xl).clip(true)
                    .shadow({ radius: 32, color: '#66000000', offsetY: 12 })
                  Row({ space: 12 }) {
                    Text(this.current()!.title).fontSize(26).lineHeight(32).fontWeight(FontWeight.Bold)
                      .fontColor(C.primary).maxLines(3).layoutWeight(1)
                    Stack() {
                      SymbolGlyph(this.current()!.favorite ? $r('sys.symbol.star_fill') : $r('sys.symbol.star'))
                        .fontSize(22).fontColor([this.current()!.favorite ? C.primary : C.secondary])
                    }.id('s2arm-favorite').width(L.target).height(L.target).onClick(this.onFavorite)
                      .accessibilityText(this.current()!.favorite ? $r('app.string.unfavorite') : $r('app.string.favorite'))
                  }.width('100%').alignItems(VerticalAlign.Top)
                  if (this.message.length > 0) Text(this.message).fontSize(14).fontColor(C.error)
                  Row({ space: 8 }) {
                    SymbolGlyph($r('sys.symbol.play_fill')).fontSize(18).fontColor([C.inverse])
                    Text(this.startGameLabel(this.current()!)).fontSize(17).fontWeight(FontWeight.Medium)
                      .fontColor(C.inverse)
                  }.id('s2arm-detail-start').width('100%').height(52).justifyContent(FlexAlign.Center)
                    .borderRadius(R.pill).backgroundColor(this.ready ? C.primary : '#66F5F5F7')
                    .onClick(() => { if (this.ready) this.onStart(); })
                  Column() {
                    this.settingsRow($r('sys.symbol.square_grid_2x2'), $r('app.string.touch_layout'), this.touchValue, 's2arm-detail-touch', this.onControls)
                  }.borderRadius(R.lg).backgroundColor(C.elevated).clip(true)
                  Column() {
                    this.settingsRow($r('sys.symbol.square_grid_2x2'), $r('app.string.display_settings'), this.displayValue, 's2arm-detail-display', this.onDisplay)
                    Divider().color(C.separator).margin({ left: 50 })
                    this.settingsRow($r('sys.symbol.gearshape'), $r('app.string.game_language'), this.languageValue, 's2arm-detail-language', this.onLanguage)
                  }.borderRadius(R.lg).backgroundColor(C.elevated).clip(true)
                  Column() {
                    this.settingsRow($r('sys.symbol.arrow_down_to_line'), $r('app.string.save_export'), '', 's2arm-detail-save-export', () => { this.onExportSave(this.current()!.key); })
                    Divider().color(C.separator).margin({ left: 50 })
                    this.settingsRow($r('sys.symbol.folder_badge_plus'), $r('app.string.save_import'), '', 's2arm-detail-save-import', () => { this.onImportSave(this.current()!.key); })
                    Divider().color(C.separator).margin({ left: 50 })
                    this.settingsRow($r('sys.symbol.xmark'), $r('app.string.delete_game_keep_saves'), '', 's2arm-detail-delete', () => { this.onDeleteGame(this.current()!.key); })
                  }.borderRadius(R.lg).backgroundColor(C.elevated).clip(true)
                }.alignItems(HorizontalAlign.Start)
                  .padding({ left: this.inset() + this.leftAvoid, right: this.inset() + this.rightAvoid, top: 8, bottom: 40 + this.bottomAvoid })
                  .width('100%')
              }
            }.layoutWeight(1).width('100%').scrollBar(BarState.Off).edgeEffect(EdgeEffect.Spring)
          }.width('100%').height('100%').padding({ top: this.topAvoid })
        }.width('100%').height('100%')
      }.hideTitleBar(true).backgroundColor(C.base)
    }
  }

  build() {
    Navigation(this.paths) {
      Stack() {
        this.ambient()
        this.library()
      }.width('100%').height('100%')
    }.mode(NavigationMode.Stack).hideTitleBar(true).navDestination(this.destination)
      .width('100%').height('100%').backgroundColor(C.base)
      .onAreaChange((_old: Area, area: Area) => {
        this.pageWidth = Number(area.width);
        this.pageHeight = Number(area.height);
      })
  }
}
