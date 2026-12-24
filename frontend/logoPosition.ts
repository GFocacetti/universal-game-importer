// A game's logo on the banner of its page. Steam draws a custom logo only once it has a place for it:
// the one the user chose, or the official logo's. A Steam game with no official logo has neither, and
// its custom logo stays invisible until the user moves it (Steam looks after non-Steam games itself).
import { bigPicture, gamepadWindow, mainWindowPath } from 'location';
import { isSteamApp } from 'steamApps';

declare const appStore: any;
declare const appDetailsStore: any;

// Where Steam's own "Adjust logo position" starts from
const DEFAULT_POSITION = { pinnedPosition: 'BottomLeft', nWidthPct: 50, nHeightPct: 50 };
const CHECK_MS = 500;
// Not saved again before this, should Steam not keep it
const RETRY_MS = 60_000;
const saved = new Map<number, number>();

function placeLogo(appid: number) {
	if (!isSteamApp(appid)) return;
	const overview = appStore.GetAppOverviewByAppID(appid);
	if (!appStore.GetCustomLogoImageURLs(overview).length) return;
	// Only once Steam has read both the game's details and the chosen position (none: undefined)
	const data = appDetailsStore.GetAppData(appid);
	if (!data?.details || !data.BHasCurrentCustomImageInfo(overview.rt_custom_image_mtime)) return;
	if (data.customImageInfo?.logoPosition || appDetailsStore.GetLogoImages(overview).logoPosition) return;
	if (Date.now() - (saved.get(appid) ?? 0) < RETRY_MS) return;
	saved.set(appid, Date.now());
	appDetailsStore.SaveCustomLogoPosition(overview, DEFAULT_POSITION)?.catch?.((err: unknown) => console.error('[UGI] logo position', appid, err));
}

// The page shown, on the desktop or in Big Picture
export function watchLogoPosition() {
	setInterval(() => {
		try {
			const path: string = bigPicture() ? (gamepadWindow()?.m_history?.location?.pathname ?? '') : mainWindowPath();
			const appid = Number(path.match(/^\/library\/app\/(\d+)/)?.[1] ?? 0);
			if (appid) placeLogo(appid);
		} catch (err) {
			console.error('[UGI] logo position', err);
		}
	}, CHECK_MS);
}
