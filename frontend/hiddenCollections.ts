// Collections hidden on this PC. Steam keeps collections with the account, so one made on another
// computer (Heroic's on Linux, for example) shows here too, even when it can never have a game
// playable here. UGI takes such collections out of Steam's lists on this PC only: the library's list,
// "Your collections" and the Home shelves. They stay in the account, and on the other computers.
//
// Steam's lists are mobx computed values: their derivation is wrapped with a filter, and an observable
// box (made with mobx's own class, taken from one of Steam's stores) tells them to recompute when the
// hidden set changes.
import { LANGUAGES } from 'i18n';
import { LAUNCHER_NAMES, launcherHere } from 'steamApps';
import { UgiState } from 'types';

type Collection = { id: string; displayName: string };
declare const collectionStore: object;
declare const showcaseStore: object;

let hidden = new Set<string>();
let box: { get(): number; set(v: number): void } | null = null;
let originalCollections: ((this: unknown) => Collection[]) | null = null;
let originalShowcases: ((this: unknown) => any[]) | null = null;

const admOf = (store: object): any =>
	Object.getOwnPropertySymbols(store)
		.map((s) => (store as any)[s])
		.find((v) => v && v.values_);

// Whether the store has what the list is made from: Steam's getter reads a map of the store (m_mapCollections,
// collectionsFromStorage, m_mapShowcases…), which is missing until Steam has loaded it at startup
function sourceReady(store: object, original: Function): boolean {
	const field = /this\.(\w+)\.values\(\)/.exec(String(original))?.[1];
	if (!field) return true;
	try {
		return (store as any)[field] != null;
	} catch {
		return false;
	}
}

// Wraps a computed value of a store with a filter that also depends on the box
function wrap(store: object, key: string, keep: (item: any) => boolean): ((this: unknown) => any[]) | null {
	const computed = admOf(store)?.values_?.get(key);
	if (!computed?.derivation) return null;
	const original = computed.__ugiOriginal ?? (computed.__ugiOriginal = computed.derivation);
	computed.derivation = function (this: unknown) {
		// Not loaded yet: Steam's own list, untouched
		if (!sourceReady(store, original)) return original.call(this);
		box?.get();
		const list = original.call(this);
		return Array.isArray(list) ? list.filter(keep) : list;
	};
	// Read again (with the box among its dependencies) the next time it is used; only once the store is
	// loaded, or the list would be worked out before Steam has it (and Steam's getter fails)
	const restale = () => {
		computed.dependenciesState_ = 2;
		computed.onBecomeStale_?.();
	};
	if (sourceReady(store, original)) restale();
	else {
		let tries = 0;
		const timer = setInterval(() => {
			if (sourceReady(store, original)) restale();
			else if (++tries < 600) return;
			clearInterval(timer);
		}, 500);
	}
	return original;
}

function makeBox() {
	for (const store of [collectionStore, showcaseStore]) {
		for (const value of admOf(store)?.values_?.values() ?? []) {
			if (value && 'value_' in value && typeof value.reportChanged === 'function' && !('derivation' in value)) {
				const Box = value.constructor;
				return new Box(0, value.enhancer, 'ugiHiddenCollections', false, value.equals);
			}
		}
	}
	return null;
}

let installed = false;
// Hooks Steam's lists, hiding the given collections from the start (the ones computed last time:
// reading Steam's collections this early would break its library)
export function installHiddenCollections(ids: string[] = []): void {
	if (installed) return;
	try {
		hidden = new Set(ids);
		box = makeBox();
		if (!box) return console.warn('[UGI] hidden collections: no mobx value to copy');
		originalCollections = wrap(collectionStore, 'userCollections', (c: Collection) => !hidden.has(c.id));
		originalShowcases = wrap(showcaseStore, 'showcases', (s: { strCollectionId?: string }) => !s?.strCollectionId || !hidden.has(s.strCollectionId));
		installed = true;
	} catch (err) {
		console.error('[UGI] hidden collections', err);
	}
}

// Every collection of the user, the hidden ones too (UGI's own pages list them all)
export function allCollections(): Collection[] {
	try {
		const list = originalCollections ? originalCollections.call(collectionStore) : (collectionStore as any).userCollections;
		return [...(list ?? [])];
	} catch {
		return [];
	}
}

// Every Home shelf, the hidden ones too
export function allShowcases(): { nShowcaseId: number; strCollectionId: string }[] {
	try {
		const list = originalShowcases ? originalShowcases.call(showcaseStore) : (showcaseStore as any).showcases;
		return [...(list ?? [])];
	} catch {
		return [];
	}
}

// Every name a launcher's collection can have, in all of UGI's languages ('manual': games added by hand)
export function launcherCollectionNames(launcher: string): string[] {
	if (launcher === 'manual') return [...new Set(LANGUAGES.map((l) => l.strings['launcher.manual']))];
	return LAUNCHER_NAMES[launcher] ? [LAUNCHER_NAMES[launcher]] : [];
}

// The launcher a collection belongs to, by its name (made by UGI on this or another computer)
export function launcherOfCollection(name: string): string | undefined {
	for (const id of [...Object.keys(LAUNCHER_NAMES), 'manual']) if (launcherCollectionNames(id).includes(name)) return id;
	return undefined;
}

// Hidden unless the user says otherwise: a launcher's collection that can't have a game playable on
// this PC (a launcher UGI doesn't read on this system, with none of its games imported here)
export function hiddenByDefault(state: UgiState, c: Collection): boolean {
	const launcher = launcherOfCollection(c.displayName);
	if (!launcher || launcher === 'manual' || launcherHere(launcher)) return false;
	return !Object.values(state.imported).some((e) => e.launcher === launcher);
}

export function isHiddenHere(state: UgiState, c: Collection): boolean {
	const choice = state.settings.collections_here?.[c.id];
	return choice === undefined ? hiddenByDefault(state, c) : !choice;
}

// Works out the hidden collections from the state, applies them and keeps them for the next start.
// Returns true when the list changed (the state then needs saving).
export function refreshHiddenCollections(state: UgiState): boolean {
	const ids = allCollections()
		.filter((c) => isHiddenHere(state, c))
		.map((c) => c.id)
		.sort();
	const before = [...(state.hidden_collections ?? [])].sort();
	hidden = new Set(ids);
	box?.set(box.get() + 1);
	state.hidden_collections = ids;
	return before.join() !== ids.join();
}

// The user's choice for one collection on this PC
export function setCollectionShown(state: UgiState, id: string, shown: boolean): void {
	state.settings.collections_here = { ...(state.settings.collections_here ?? {}), [id]: shown };
	refreshHiddenCollections(state);
}
