import { definePlugin, DialogButton, IconsModule, Navigation, routerHook } from '@steambrew/client';
import React from 'react';
import UgiPage from 'UgiPage';
import { initLanguage, setLanguage, t } from 'i18n';
import { setupLibraryMenu, UGI_ROUTE } from 'menu';
import { patchLibraryContextMenu } from 'contextMenu';
import { loadState } from 'backend';
import { mainDocument, waitForMainDocument } from 'overlay';
import { startPeriodicCheck } from 'checker';
import { startGameInfo } from 'GameInfoSection';
import { prefetchInfo } from 'gameInfo';
import { prefetchAchievements, watchAchievements } from 'Achievements';
import { watchLogoPosition } from 'logoPosition';
import { nameSteamCopies } from 'steamCopies';
import { installHiddenCollections } from 'hiddenCollections';
import { setPendingSection } from 'pending';

declare global {
	interface Window {
		__ugi_route_registered__?: boolean;
		__ugi_context_menu__?: { unpatch: () => void };
		__ugi_started__?: boolean;
		__ugi_game_info__?: boolean;
	}
}

function openUgiSettings() {
	setPendingSection('settings');
	Navigation.Navigate(UGI_ROUTE);
}

// The plugin's settings panel (Configure / the gear in the plugin list): UGI's settings live in the UGI page, so
// it goes straight there. A window holding the panel (Redline's options window) is closed with its own ×; a side
// panel (Millennium) has none and stays. The text and button remain in case navigating doesn't happen.
function PluginPanel() {
	const ref = React.useRef<HTMLDivElement>(null);
	React.useEffect(() => {
		openUgiSettings();
		const close = ref.current?.closest('.ModalPosition')?.querySelector<HTMLElement>('.ModalPosition_Dismiss .closeButton');
		close?.dispatchEvent(new MouseEvent('click', { bubbles: true }));
	}, []);
	return (
		<div ref={ref} style={{ padding: '8px 0' }}>
			<p>{t('panel.text')}</p>
			<DialogButton onClick={openUgiSettings}>{t('panel.open')}</DialogButton>
		</div>
	);
}

// Right after Steam starts the backend may not answer yet (a call can even hang): retry with a timeout
async function loadStateWhenReady() {
	for (let attempt = 0; attempt < 60; attempt++) {
		try {
			return await Promise.race([
				loadState(),
				new Promise<never>((_, reject) => setTimeout(() => reject(new Error('timeout')), 5000)),
			]);
		} catch {
			await new Promise((r) => setTimeout(r, 2000));
		}
	}
	return loadState();
}

async function waitForStableMainWindow() {
	let last = mainDocument();
	let stableFor = 0;
	for (let i = 0; i < 120 && stableFor < 5; i++) {
		await new Promise((r) => setTimeout(r, 1000));
		const now = mainDocument();
		stableFor = now && now === last ? stableFor + 1 : 0;
		last = now;
	}
}

async function onStartup() {
	const doc = await waitForMainDocument();
	const state = await loadStateWhenReady();
	setLanguage(state.settings.language);
	// The collections hidden on this PC, as worked out last time (worked out again once Steam has settled)
	installHiddenCollections(state.hidden_collections);
	if (!state.onboarded && doc) {
		// Steam replaces its first window a few seconds after startup: wait for the final one,
		// then open the UGI page, where the setup is shown
		await waitForStableMainWindow();
		Navigation.Navigate(UGI_ROUTE);
	}
	startPeriodicCheck().catch((err) => console.error('[UGI] periodic check failed', err));
	// Once Steam has settled: games also in Steam's library named apart, information for games imported
	// before it was saved at import, then the achievements, again every day while Steam stays open
	const prefetch = () =>
		loadState()
			.then((current) => {
				nameSteamCopies(current);
				return prefetchInfo(current, Object.keys(current.imported)).then(() => prefetchAchievements(current));
			})
			.catch((err) => console.error('[UGI] prefetch failed', err));
	setTimeout(() => {
		prefetch();
		setInterval(prefetch, 24 * 60 * 60 * 1000);
	}, 30_000);
}

export default definePlugin(async () => {
	await initLanguage();
	if (!window.__ugi_route_registered__) {
		window.__ugi_route_registered__ = true;
		routerHook.addRoute(UGI_ROUTE, UgiPage, { exact: true });
	}
	setupLibraryMenu();
	if (!window.__ugi_context_menu__) window.__ugi_context_menu__ = patchLibraryContextMenu();
	if (!window.__ugi_game_info__) {
		window.__ugi_game_info__ = true;
		startGameInfo();
		watchAchievements();
		watchLogoPosition();
	}
	if (!window.__ugi_started__) {
		window.__ugi_started__ = true;
		onStartup().catch((err) => console.error('[UGI] startup failed', err));
	}

	return {
		title: 'UGI – Universal Game Importer',
		icon: <IconsModule.Settings />,
		content: <PluginPanel />,
	};
});
