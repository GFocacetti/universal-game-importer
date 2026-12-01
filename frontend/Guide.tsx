import React from 'react';
import { Img } from 'Img';
import guideImages from 'guideImages';
import { t } from 'i18n';
import { openUrl } from 'steamApps';

// Epic's sign-in page: once signed in, it shows the code to paste in UGI
export const EPIC_LOGIN = 'https://www.epicgames.com/id/login?redirectUrl=' +
	encodeURIComponent('https://www.epicgames.com/id/api/redirect?clientId=34a02cf8f4414e29b15921876da36f9a&responseType=code');

export type GuideId = 'sgdb' | 'rawg' | 'xbl' | 'epic';

// Where each key or code is made, and how many steps it takes there. link: the address the first step
// names (the same in every language), shown as a link to that page
const GUIDES: Record<GuideId, { site: string; url: string; steps: number; link?: { text: string; url: string } }> = {
	sgdb: { site: 'SteamGridDB', url: 'https://www.steamgriddb.com/profile/preferences/api', steps: 5, link: { text: 'steamgriddb.com', url: 'https://www.steamgriddb.com' } },
	rawg: { site: 'RAWG', url: 'https://rawg.io/apidocs', steps: 4, link: { text: 'rawg.io/apidocs', url: 'https://rawg.io/apidocs' } },
	xbl: { site: 'OpenXBL', url: 'https://xbl.io', steps: 3, link: { text: 'xbl.io', url: 'https://xbl.io' } },
	epic: { site: 'Epic Games', url: EPIC_LOGIN, steps: 2 },
};

// A step's text with the site's address in it made clickable
function withLink(text: string, link?: { text: string; url: string }) {
	const at = link ? text.indexOf(link.text) : -1;
	if (!link || at < 0) return text;
	return (
		<>
			{text.slice(0, at)}
			<a className="ugi-guide-site" onClick={() => openUrl(link.url)}>{link.text}</a>
			{text.slice(at + link.text.length)}
		</>
	);
}

// The steps on a site, each with a picture of that page (the part to click framed in blue), and a
// button that opens the site
export function GuideSteps({ id }: { id: GuideId }) {
	const guide = GUIDES[id];
	return (
		<>
			<ol className="ugi-guide">
				{Array.from({ length: guide.steps }, (_, i) => {
					const image = guideImages[`${id}-${i + 1}`];
					return (
						<li key={i}>
							{withLink(t(`guide.${id}.${i + 1}` as any), i === 0 ? guide.link : undefined)}
							{image && <Img src={image} alt="" />}
						</li>
					);
				})}
			</ol>
			<p><button className="ugi-btn secondary" onClick={() => openUrl(guide.url)}>{t('guide.open', { site: guide.site })}</button></p>
		</>
	);
}
