import { callable } from '@steambrew/client';
import { loadState, saveState, scan, unquote } from 'backend';
import { classify } from 'classifier';
import { applyEntry, planSync, steamShortcuts, SteamShortcut, SyncPlan, unquotePath } from 'importer';
import { folderOf } from 'platform';
import { Game, LauncherStatus, UgiState } from 'types';

export type ScanOutcome = { plan: SyncPlan; launchers: LauncherStatus[]; games: Game[] };

// Scans the enabled launchers (with custom paths), classifies Store apps and plans the sync.
// Remembers when the check ran and what each launcher reported.
const missingFiles = callable<[{ a_paths: string }], string>('ugi_missing_files');

// Programs of games added by hand that are no longer there (lowercase)
async function missingPrograms(state: UgiState): Promise<Set<string>> {
	const exes = Object.values(state.imported).filter((e) => e.launcher === 'manual' && e.exe).map((e) => unquotePath(e.launch?.exe || e.exe));
	if (!exes.length) return new Set();
	try {
		const list = JSON.parse(unquote(await missingFiles({ a_paths: JSON.stringify(exes) })));
		return new Set((Array.isArray(list) ? list : []).map((p: unknown) => String(p).toLowerCase()));
	} catch {
		return new Set();
	}
}

// Games added by hand follow their shortcut in Steam: when the user moves a game and points its
// shortcut to the new place (in Steam's Properties, or after reinstalling Windows and restoring a
// backup), UGI takes the new program, so the game isn't taken for one that was uninstalled and the
// next backup keeps the right place. Returns whether anything changed.
function followShortcuts(state: UgiState, shortcuts: SteamShortcut[]): boolean {
	const byAppid = new Map(shortcuts.map((s) => [s.appid, s]));
	let changed = false;
	for (const entry of Object.values(state.imported)) {
		const shortcut = byAppid.get(entry.appid);
		if (entry.launcher !== 'manual' || entry.launch?.command || !shortcut?.exe) continue;
		const known = entry.launch?.exe || entry.exe;
		if (unquotePath(shortcut.exe).toLowerCase() === unquotePath(known).toLowerCase()) continue;
		if (entry.launch?.exe) entry.launch = { ...entry.launch, exe: shortcut.exe, start_dir: shortcut.start_dir };
		else Object.assign(entry, { exe: shortcut.exe, start_dir: shortcut.start_dir });
		changed = true;
	}
	return changed;
}

const emptyDir = (dir: string | undefined) => !unquotePath(dir).trim();

// UGI up to 0.67.13 read every shortcut's start folder as empty, so a shortcut added in Steam and taken over
// by UGI got an empty "Start in". Such games take the folder their shortcut has in Steam, or, when that is
// empty too, their program's folder (what Steam sets when a game is added) is put back in Steam.
function repairStartFolders(state: UgiState, shortcuts: SteamShortcut[]) {
	const byAppid = new Map(shortcuts.map((s) => [s.appid, s]));
	for (const [id, entry] of Object.entries(state.imported)) {
		if (entry.launcher !== 'manual' || entry.launch?.command || entry.launch?.exe || entry.launch?.start_dir || !emptyDir(entry.start_dir)) continue;
		const shortcut = byAppid.get(entry.appid);
		const exe = unquotePath(entry.exe);
		if (!shortcut || !exe) continue;
		const fromSteam = !emptyDir(shortcut.start_dir);
		entry.start_dir = fromSteam ? shortcut.start_dir : `"${folderOf(exe)}"`;
		if (entry.manual && emptyDir(entry.manual.start_dir)) entry.manual = { ...entry.manual, start_dir: entry.start_dir };
		if (!fromSteam) applyEntry(id, entry);
	}
}

export async function runScan(): Promise<ScanOutcome> {
	const state = await loadState();
	const enabled: Record<string, boolean> = {};
	const paths: Record<string, string> = {};
	for (const [id, cfg] of Object.entries(state.settings.launchers ?? {})) {
		if (cfg.enabled === false) enabled[id] = false;
		if (cfg.path) paths[id] = cfg.path;
	}
	const result = await scan({ enabled, paths });
	await classify(result.games, state);
	state.last_check = new Date().toISOString();
	state.last_launchers = result.launchers;
	const shortcuts = await steamShortcuts();
	followShortcuts(state, shortcuts);
	repairStartFolders(state, shortcuts);
	await saveState(state);
	return { plan: planSync(result.games, result.launchers, state, shortcuts, await missingPrograms(state)), launchers: result.launchers, games: result.games };
}

