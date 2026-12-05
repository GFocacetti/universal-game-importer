export type Game = {
	id: string;
	launcher: string;
	name: string;
	exe: string;
	start_dir: string;
	launch_options: string;
	icon?: string | null;
	// game: imported by default · uncertain: shown unticked · app: listed under "other apps", unticked
	kind?: 'game' | 'uncertain' | 'app';
	// Microsoft Store package family, used to classify Xbox entries
	store_family?: string;
	// false: Steam's overlay turned off for this game (kept from the imported entry)
	overlay?: boolean;
	// The user's launch settings (kept from the imported entry)
	launch?: LaunchSettings;
};

// Set in the game's window. direct: start exe instead of the launcher, through UGI's launch helper.
// For games added by hand exe,
// start_dir and args change the shortcut itself. closed: seconds without a window before the game
// counts as closed (launch helper only; 60 when not set).
export type LaunchSettings = {
	direct?: boolean;
	exe?: string;
	start_dir?: string;
	args?: string;
	closed?: number;
	// The command written by hand: used as it is, in place of everything above and the overlay switch
	command?: { exe: string; launch_options: string };
};

export type LauncherStatus = {
	id: string;
	name: string;
	enabled: boolean;
	count: number;
	error?: string;
	// Some of the launcher's files couldn't be read (its games are then not removed)
	unreadable?: number;
	// The launcher accepts a custom folder, and whether it was found on this PC
	supports_path?: boolean;
	installed?: boolean;
};

export type ScanResult = {
	launchers: LauncherStatus[];
	games: Game[];
};

export type ImportedEntry = {
	appid: number;
	name: string;
	launcher: string;
	// How the shortcut was created, to detect when it needs updating
	exe?: string;
	start_dir?: string;
	launch_options?: string;
	// A shortcut the user had added by hand and UGI took over: how it was, to put it back
	manual?: ShortcutFields;
	// false: Steam's overlay turned off for this game (see withOverlay)
	overlay?: boolean;
	// Games added in UGI's page: when (milliseconds)
	added?: number;
	launch?: LaunchSettings;
	profile?: GameProfile;
	// The game's own frame on its covers (none: the one of its launcher)
	frame?: FrameChoice;
};

// What goes over a game's covers: nothing, its launcher's icon in a corner, or a SteamGridDB template
// with a transparent window (one for the vertical cover, one for the horizontal one)
export type FrameChoice = { kind: 'none' } | { kind: 'badge'; icon?: string } | { kind: 'template'; v?: string; h?: string };

// Chosen in the game's window when the name alone finds the wrong game: where its information
// comes from (a Steam store page or a RAWG game) and which SteamGridDB game its images come from
export type ProfileChoice = { id: number; name: string; year?: string };
export type GameProfile = {
	info?: ProfileChoice & { source: 'steam' | 'rawg' };
	sgdb?: ProfileChoice;
};

export type ShortcutFields = { name: string; exe: string; start_dir: string; launch_options: string };

export type UgiState = {
	imported: Record<string, ImportedEntry>;
	excluded: Record<string, boolean>;
	// Microsoft Store classification cache: package family -> game / app
	store_kinds: Record<string, 'game' | 'app'>;
	settings: UgiSettings;
	// Per launcher: the collection / Home shelf UGI created, or that the user turned off in the Launcher section
	collections: Record<string, CollectionInfo>;
	// SteamGridDB game id per appid, and shortcuts whose icon UGI already set
	sgdb_ids: Record<string, number>;
	custom_icons: Record<string, boolean>;
	// Last check (ISO date) and what each launcher reported
	last_check?: string;
	last_launchers?: LauncherStatus[];
	// First-install setup completed
	onboarded?: boolean;
	// Cover frames of Steam collections (id -> frame, when applied: the latest wins), and the frame
	// last drawn on each game's covers (appid -> frames.ts frameSig)
	collection_frames?: Record<string, { frame: FrameChoice; applied: number }>;
	framed?: Record<string, string>;
	// Steam collections hidden on this PC, as last worked out (hiddenCollections.ts): hidden at once at startup
	hidden_collections?: string[];
};

export type UgiSettings = {
	collections: boolean;
	shelves: boolean;
	sgdb_key?: string;
	// Optional: game descriptions from RAWG when the stores don't know the game
	rawg_key?: string;
	// Optional: Xbox achievements of every game through OpenXBL (xbl.io)
	xbl_key?: string;
	// Prefer animated images when SteamGridDB has them
	animated?: boolean;
	// A Steam notification for each achievement unlocked while playing (on unless turned off)
	achievement_toasts?: boolean;
	// The store page (player, description, requirements...) on the pages of Steam's own games too (off unless turned on)
	steam_pages?: boolean;
	// Include WebP images (on by default, can be turned off)
	webp?: boolean;
	theme?: 'steam' | 'modern';
	// 'auto' follows Steam's language; else the code of a language in i18n's LANGUAGES
	language?: string;
	// How often to look for new games
	check_interval?: 'off' | 'daily' | 'weekly' | 'monthly';
	// Cover size in the Games grid, separate on the desktop and in Big Picture: a step of its sizes
	// (the middle one unless changed)
	grid_zoom_pc?: number;
	grid_zoom_bp?: number;
	// Per launcher: turned off, or a custom folder
	launchers?: Record<string, { enabled?: boolean; path?: string; frame?: FrameChoice }>;
	// Steam collections shown (true) or hidden (false) on this PC by the user's choice; the others follow
	// hiddenCollections.ts's default
	collections_here?: Record<string, boolean>;
	// Gallery filters per image type ("0".. "4")
	filters?: Record<string, { style?: string; dimension?: string; webp?: boolean; nsfw?: string; humor?: string }>;
};

type CollectionInfo = {
	collection_id?: string;
	shelf_id?: number;
	off_collection?: boolean;
	off_shelf?: boolean;
	// The games UGI put in the collection (others added by the user stay)
	apps?: number[];
};
