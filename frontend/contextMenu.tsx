// "Custom images (UGI)" entry in the library's right-click menu, opening the gallery.
// In Big Picture, which has no LIBRARY menu, a "UGI" entry opening the UGI page comes after it.
// On a collection's menu: "Hide on this PC" (hiddenCollections.ts).
// Hooking technique from steam-easygrid by luthor112 (MIT), see THIRD_PARTY_NOTICES.md
import { afterPatch, fakeRenderComponent, findInReactTree, findInTree, findModuleByExport, findModuleExport, MenuItem, Navigation } from '@steambrew/client';
import React from 'react';
import { openGallery } from 'Gallery';
import { t } from 'i18n';
import { mainDocument } from 'overlay';
import { bigPicture, gamepadDocument } from 'location';
import { UGI_ROUTE } from 'menu';
import { loadState, saveState } from 'backend';
import { setCollectionShown } from 'hiddenCollections';

declare const appStore: { GetAppOverviewByAppID(appid: number): { display_name?: string } | undefined };

const KEY = 'ugi-images';
const HIDE_KEY = 'ugi-hide-collection';
const PAGE_KEY = 'ugi-page';

const isPropertiesMenuItem = (node: any): boolean => {
	const selected = node?.props?.onSelected?.toString?.() ?? node?.onSelected?.toString?.() ?? '';
	return selected.includes('AppProperties');
};

const isAppContextMenu = (items: any): boolean =>
	Array.isArray(items) && items.length > 0 && Boolean(findInReactTree(items, (node: any) => isPropertiesMenuItem(node) || Boolean(node?.app?.appid)));

const findAppId = (tree: any, owner: any): number | undefined => {
	if (owner?.pendingProps?.overview?.appid) return owner.pendingProps.overview.appid;
	const found = findInTree(tree, (node: any) => node?.app?.appid || node?.overview?.appid, { walkable: ['props', 'children', '_owner', 'pendingProps'] });
	return found?.app?.appid ?? found?.overview?.appid;
};

function insertItem(items: any[], appid: number): boolean {
	if (!appid || items.find((item: any) => item?.key === KEY)) return false;
	const entry = (
		<MenuItem
			key={KEY}
			onClick={() => {
				const doc = (bigPicture() && gamepadDocument()) || mainDocument();
				if (doc) openGallery(appid, appStore.GetAppOverviewByAppID(appid)?.display_name ?? String(appid), doc);
			}}
		>
			{t('ctx.images')}
		</MenuItem>
	);
	const entries = [entry];
	if (bigPicture())
		entries.push(
			<MenuItem key={PAGE_KEY} onClick={() => Navigation.Navigate(UGI_ROUTE)}>
				{t('menu.item')}
			</MenuItem>,
		);
	const properties = items.findIndex((item: any) => Boolean(findInReactTree([item], isPropertiesMenuItem)));
	if (properties === -1) items.push(...entries);
	else items.splice(properties, 0, ...entries);
	return true;
}

// "Hide on this PC" on a collection's menu, at its end
function insertHideItem(items: any[], collectionId: string): void {
	if (items.find((item: any) => item?.key === HIDE_KEY)) return;
	items.push(
		<MenuItem
			key={HIDE_KEY}
			onClick={async () => {
				const state = await loadState();
				setCollectionShown(state, collectionId, false);
				await saveState(state);
			}}
		>
			{t('ctx.hideCollection')}
		</MenuItem>,
	);
}

/**
 * Steam clients from 2026-11-18 on have no LibraryContextMenu module to find; with Redline the game menu's class is
 * still found (findLibraryContextMenu), otherwise the game entries come from here too. The menu's item list is drawn
 * by a class component (props: labelId, label, children) that isn't reachable before a menu opens, so the
 * first time a menu appears (or at startup, from the top menus) it is found from its items' React fiber and
 * its props are hooked once: when the menu belongs to a game (an `overview` with an appid above it), the
 * UGI entries are added to its items; when it belongs to a collection (a `strCollectionId` above it), the
 * entry hiding it. Older clients add the game entries through LibraryContextMenu, and only the collection
 * entry here (apps: false).
 */
const fiberOf = (el: Element): any => {
	const key = Object.keys(el).find((k) => k.startsWith('__reactFiber$'));
	return key ? (el as any)[key] : null;
};

// What the menu belongs to: the first game or collection above it
function menuOwner(instance: any): { appid?: number; collection?: string } {
	for (let fiber = instance?._reactInternals; fiber; fiber = fiber.return) {
		const props = fiber.memoizedProps;
		if (props?.overview?.appid) return { appid: props.overview.appid };
		if (typeof props?.strCollectionId === 'string') return { collection: props.strCollectionId };
	}
	return {};
}

// Steam's own lists that aren't collections the user made
const isSystemCollection = (id: string) => id === 'uncategorized' || id.startsWith('type-');

function patchMenuFromOpenedMenus(apps: boolean): { unpatch: () => void } {
	let patched: { proto: any } | null = null;
	let active = true;
	const observers: MutationObserver[] = [];

	/** The menu list class: a class component with a labelId prop above any menu item of the document */
	const findMenuList = (doc: Document): any => {
		for (const item of Array.from(doc.querySelectorAll('.contextMenuItem, .MenuItem'))) {
			let fiber = fiberOf(item);
			while (fiber && !(fiber.tag === 1 && fiber.memoizedProps && 'labelId' in fiber.memoizedProps)) fiber = fiber.return;
			if (fiber?.elementType?.prototype?.render) return fiber;
		}
		return null;
	};

	const tryPatch = (doc: Document) => {
		if (patched) return;
		const fiber = findMenuList(doc);
		if (!fiber) return;
		const MenuClass = fiber.elementType;
		/**
		 * The class is a mobx observer: on its first render mobx fixes its own render on the instance
		 * (neither writable nor configurable), and Steam keeps reusing that instance for every menu, so
		 * render can't be wrapped. React assigns the new props to the instance right before each render
		 * instead: an accessor for `props` adds the UGI entries to the items as they arrive.
		 */
		const store = new WeakMap<object, any>();
		const addEntry = (instance: any, props: any) => {
			try {
				const items = props?.children;
				if (!Array.isArray(items)) return;
				const owner = menuOwner(instance);
				if (owner.appid) {
					if (apps) insertItem(items, owner.appid);
				} else if (owner.collection && !isSystemCollection(owner.collection)) insertHideItem(items, owner.collection);
			} catch (e) {
				console.warn('[UGI] context menu entry', e);
			}
		};
		// New instances: React.Component's constructor assigns props, which the prototype accessor catches.
		// Other plugins (Steaming Hot Profile) may hook the same accessor: one already there is kept and called first.
		const previous = Object.getOwnPropertyDescriptor(MenuClass.prototype, 'props');
		Object.defineProperty(MenuClass.prototype, 'props', {
			configurable: true,
			get(this: object) {
				return previous?.get ? previous.get.call(this) : store.get(this);
			},
			set(this: object, props: any) {
				if (previous?.set) previous.set.call(this, props);
				else store.set(this, props);
				if (active) addEntry(this, props);
			},
		});
		// The instance found here already holds its props as its own: move them behind the accessor
		const instance = fiber.stateNode;
		if (instance && Object.getOwnPropertyDescriptor(instance, 'props')?.configurable) {
			const props = instance.props;
			delete instance.props;
			instance.props = props;
		}
		patched = { proto: MenuClass.prototype };
		observers.forEach((o) => o.disconnect());
	};

	// Steam's top menus (LIBRARY, Steam...) use the same list class and are created at startup, so the
	// hook is in place before the first right click
	const scanPopups = () =>
		(window as any).g_PopupManager?.m_mapPopups?.forEach?.((popup: any) => {
			const doc = popup?.m_popup?.document;
			if (doc) tryPatch(doc);
		});
	scanPopups();

	const watched = new Set<Document>();
	const watch = (doc: Document | null | undefined) => {
		if (!doc?.body || watched.has(doc)) return;
		watched.add(doc);
		const observer = new MutationObserver(() => tryPatch(doc));
		observer.observe(doc.body, { childList: true, subtree: true });
		observers.push(observer);
	};
	// The main window (and Big Picture's) may not exist yet when the plugin loads
	const timer = setInterval(() => {
		if (patched) return clearInterval(timer);
		scanPopups();
		watch(mainDocument());
		watch(gamepadDocument());
	}, 2000);
	watch(mainDocument());
	watch(gamepadDocument());

	return {
		unpatch: () => {
			clearInterval(timer);
			observers.forEach((o) => o.disconnect());
			active = false;
		},
	};
}

/**
 * The class component drawing a game's menu in the library. Older clients: through the LibraryContextMenu module.
 * Steam clients from 2026-11-18 on keep it inside their code; Redline makes such components reachable, and it is
 * found by its own methods. Without them (other loaders) it isn't found, and the menu is hooked when it opens.
 */
function findLibraryContextMenu(): any {
	const module = findModuleByExport((exp: any) => exp?.toString && exp.toString().includes('().LibraryContextMenu'));
	const component = Object.values(module ?? {}).find((sibling: any) => sibling?.toString?.().includes('navigator:')) as any;
	const found = component ? fakeRenderComponent(component)?.type : null;
	if (found?.prototype?.render) return found;
	return findModuleExport((exp: any) => {
		if (typeof exp !== 'function' || !exp.prototype?.render) return false;
		const source = exp.toString();
		return source.includes('m_hAppDetails') && source.includes('GetTargetApps(){') && source.includes('AddToFavorites(');
	});
}

export function patchLibraryContextMenu(): { unpatch: () => void } {
	const LibraryContextMenu = findLibraryContextMenu();
	if (!LibraryContextMenu?.prototype?.render) return patchMenuFromOpenedMenus(true);
	const collections = patchMenuFromOpenedMenus(false);

	let inner: any = null;
	const outer = afterPatch(LibraryContextMenu.prototype, 'render', (_args: any[], rendered: any) => {
		if (!inner) {
			inner = afterPatch(rendered, 'type', (_typeArgs: any[], typeRet: any) => {
				if (typeRet?.type?.prototype?.render) {
					afterPatch(typeRet.type.prototype, 'render', (_renderArgs: any[], renderRet: any) => {
						const items = renderRet?.props?.children?.[0];
						if (isAppContextMenu(items)) {
							const appid = findAppId(renderRet, renderRet?._owner);
							if (appid) insertItem(items, appid);
						}
						return renderRet;
					});
					afterPatch(typeRet.type.prototype, 'shouldComponentUpdate', ([nextProps]: any[], shouldUpdate: any) => {
						const items = nextProps?.children;
						if (isAppContextMenu(items)) {
							const appid = findAppId(nextProps, undefined);
							if (appid && insertItem(items, appid)) return true;
						}
						return shouldUpdate;
					});
				}
				return typeRet;
			});
		} else if (Array.isArray(rendered?.props?.children)) {
			const appid = findAppId(rendered, rendered?._owner);
			if (appid) insertItem(rendered.props.children, appid);
		}
		return rendered;
	});

	return {
		unpatch: () => {
			outer?.unpatch?.();
			inner?.unpatch?.();
			collections.unpatch();
		},
	};
}
