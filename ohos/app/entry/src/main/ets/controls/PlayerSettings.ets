// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import { fileIo as fs } from '@kit.CoreFileKit';

export interface TitleStringEntry { titleId: string; value: string; }
export interface TitleNumberEntry { titleId: string; value: number; }

export interface PlayerSettings {
  schema: string;
  touchFeedback: boolean;
  gameFeedback: boolean;
  hideTouchWithController: boolean;
  lastGame: string;
  showFps?: boolean;
  powerSave?: boolean;
  onboardingComplete?: boolean;
  scalingFilter?: string;
  presentFill?: number;
  hudPos?: number;
  hudShowFps?: boolean;
  hudShowMem?: boolean;
  hudShowThermal?: boolean;
  gameLanguages?: TitleStringEntry[];
  gameScalingFilters?: TitleStringEntry[];
  gamePresentFills?: TitleNumberEntry[];
  gameVolume?: number;
  rumbleLevel?: number;
}

export const GAME_LANGUAGES: string[] = ['system', 'zh-Hans', 'zh-Hant', 'en-US', 'ja-JP', 'ko-KR', 'fr-FR', 'de-DE', 'es-ES'];
export const SCALING_FILTERS: string[] = ['Bilinear', 'Nearest', 'Easu', 'Fsr'];
const SCALING_FILTERS_ALL: string[] = ['Bilinear', 'Nearest', 'Easu', 'Fsr', 'XEngine'];

function validTitleId(value: string): boolean { return value.length > 0 && value.length <= 64; }
function validLanguage(value: string): boolean { return GAME_LANGUAGES.indexOf(value) >= 0; }
function validFilter(value: string): boolean { return SCALING_FILTERS_ALL.indexOf(value) >= 0; }
function validFill(value: number): boolean { return value === 0 || value === 1 || value === 2; }

export function defaultPlayerSettings(): PlayerSettings {
  return { schema: 's2a.ohos.player-settings.v1', touchFeedback: false,
    gameFeedback: false, hideTouchWithController: true, lastGame: '',
    scalingFilter: 'Bilinear', presentFill: 0, hudPos: 0, hudShowFps: true, hudShowMem: true,
    hudShowThermal: true, gameLanguages: [], gameScalingFilters: [], gamePresentFills: [],
    gameVolume: 100, rumbleLevel: 0 };
}

export function loadPlayerSettings(files: string): PlayerSettings {
  const fallback = defaultPlayerSettings();
  try {
    const path = files + '/player-settings.json';
    if (!fs.accessSync(path) || fs.statSync(path).size > 16384) return fallback;
    const value = JSON.parse(fs.readTextSync(path)) as PlayerSettings;
    if (value.schema !== fallback.schema || typeof value.touchFeedback !== 'boolean' ||
        typeof value.gameFeedback !== 'boolean' || typeof value.hideTouchWithController !== 'boolean' ||
        typeof value.lastGame !== 'string' || (value.lastGame !== '' && !/^[a-z0-9][a-z0-9-]{0,63}$/.test(value.lastGame))) {
      return fallback;
    }
    const out: PlayerSettings = { schema: fallback.schema, touchFeedback: value.touchFeedback,
      gameFeedback: value.gameFeedback, hideTouchWithController: value.hideTouchWithController, lastGame: value.lastGame,
      scalingFilter: 'Bilinear', presentFill: 0, hudPos: 0, hudShowFps: true, hudShowMem: true,
      hudShowThermal: true, gameLanguages: [], gameScalingFilters: [], gamePresentFills: [],
      gameVolume: 100, rumbleLevel: value.gameFeedback ? 3 : 0 };
    if (typeof value.showFps === 'boolean') out.showFps = value.showFps;
    if (typeof value.powerSave === 'boolean') out.powerSave = value.powerSave;
    if (typeof value.onboardingComplete === 'boolean') out.onboardingComplete = value.onboardingComplete;
    if (typeof value.scalingFilter === 'string' && validFilter(value.scalingFilter)) out.scalingFilter = value.scalingFilter;
    if (typeof value.presentFill === 'number' && validFill(value.presentFill)) out.presentFill = value.presentFill;
    if (typeof value.hudPos === 'number' && value.hudPos >= 0 && value.hudPos <= 4 && Math.floor(value.hudPos) === value.hudPos) out.hudPos = value.hudPos;
    if (typeof value.hudShowFps === 'boolean') out.hudShowFps = value.hudShowFps;
    if (typeof value.hudShowMem === 'boolean') out.hudShowMem = value.hudShowMem;
    if (typeof value.hudShowThermal === 'boolean') out.hudShowThermal = value.hudShowThermal;
    const gameVolume: number | undefined = value.gameVolume;
    if (typeof gameVolume === 'number' && Number.isFinite(gameVolume)) {
      out.gameVolume = Math.max(0, Math.min(100, Math.round(gameVolume)));
    }
    const rumbleLevel: number | undefined = value.rumbleLevel;
    if (typeof rumbleLevel === 'number' && Number.isFinite(rumbleLevel)) {
      out.rumbleLevel = Math.max(0, Math.min(5, Math.round(rumbleLevel)));
    }
    out.gameFeedback = (out.rumbleLevel ?? 0) > 0;
    const languages: TitleStringEntry[] = out.gameLanguages as TitleStringEntry[];
    if (Array.isArray(value.gameLanguages)) {
      for (const entry of value.gameLanguages as TitleStringEntry[]) {
        if (entry !== null && typeof entry === 'object' && typeof entry.titleId === 'string' && typeof entry.value === 'string' &&
            validTitleId(entry.titleId) && validLanguage(entry.value)) languages.push({ titleId: entry.titleId, value: entry.value });
      }
    }
    const filters: TitleStringEntry[] = out.gameScalingFilters as TitleStringEntry[];
    if (Array.isArray(value.gameScalingFilters)) {
      for (const entry of value.gameScalingFilters as TitleStringEntry[]) {
        if (entry !== null && typeof entry === 'object' && typeof entry.titleId === 'string' && typeof entry.value === 'string' &&
            validTitleId(entry.titleId) && validFilter(entry.value)) filters.push({ titleId: entry.titleId, value: entry.value });
      }
    }
    const fills: TitleNumberEntry[] = out.gamePresentFills as TitleNumberEntry[];
    if (Array.isArray(value.gamePresentFills)) {
      for (const entry of value.gamePresentFills as TitleNumberEntry[]) {
        if (entry !== null && typeof entry === 'object' && typeof entry.titleId === 'string' && typeof entry.value === 'number' &&
            validTitleId(entry.titleId) && validFill(entry.value)) fills.push({ titleId: entry.titleId, value: entry.value });
      }
    }
    return out;
  } catch (error) { return fallback; }
}

export function savePlayerSettings(files: string, value: PlayerSettings): boolean {
  try {
    const path = files + '/player-settings.json';
    const file = fs.openSync(path + '.tmp', fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
    try { fs.writeSync(file.fd, JSON.stringify(value)); fs.fsyncSync(file.fd); }
    finally { fs.closeSync(file); }
    fs.renameSync(path + '.tmp', path);
    return true;
  } catch (error) { return false; }
}

export function getGameLanguage(settings: PlayerSettings, titleId: string): string {
  const list: TitleStringEntry[] | undefined = settings.gameLanguages;
  if (list !== undefined) {
    for (const entry of list) {
      if (entry.titleId === titleId && validLanguage(entry.value)) return entry.value;
    }
  }
  return 'system';
}
export function setGameLanguage(settings: PlayerSettings, titleId: string, value: string): void {
  if (!validTitleId(titleId) || !validLanguage(value)) return;
  const list: TitleStringEntry[] = [];
  if (settings.gameLanguages !== undefined) {
    for (const entry of settings.gameLanguages) if (entry.titleId !== titleId) list.push(entry);
  }
  if (value !== 'system') list.push({ titleId: titleId, value: value });
  settings.gameLanguages = list;
}
export function getGameScalingFilter(settings: PlayerSettings, titleId: string): string {
  const list: TitleStringEntry[] | undefined = settings.gameScalingFilters;
  if (list !== undefined) {
    for (const entry of list) {
      if (entry.titleId === titleId && validFilter(entry.value)) return entry.value;
    }
  }
  return typeof settings.scalingFilter === 'string' && validFilter(settings.scalingFilter) ? settings.scalingFilter : 'Bilinear';
}
export function setGameScalingFilter(settings: PlayerSettings, titleId: string, value: string): void {
  if (!validTitleId(titleId) || !validFilter(value)) return;
  const list: TitleStringEntry[] = [];
  if (settings.gameScalingFilters !== undefined) {
    for (const entry of settings.gameScalingFilters) if (entry.titleId !== titleId) list.push(entry);
  }
  list.push({ titleId: titleId, value: value });
  settings.gameScalingFilters = list;
}
export function getGamePresentFill(settings: PlayerSettings, titleId: string): number {
  const list: TitleNumberEntry[] | undefined = settings.gamePresentFills;
  if (list !== undefined) {
    for (const entry of list) {
      if (entry.titleId === titleId && validFill(entry.value)) return entry.value;
    }
  }
  return typeof settings.presentFill === 'number' && validFill(settings.presentFill) ? settings.presentFill : 0;
}
export function setGamePresentFill(settings: PlayerSettings, titleId: string, value: number): void {
  if (!validTitleId(titleId) || !validFill(value)) return;
  const list: TitleNumberEntry[] = [];
  if (settings.gamePresentFills !== undefined) {
    for (const entry of settings.gamePresentFills) if (entry.titleId !== titleId) list.push(entry);
  }
  list.push({ titleId: titleId, value: value });
  settings.gamePresentFills = list;
}
