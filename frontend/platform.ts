// The system Steam runs on. Steam's pages carry it in their user agent ("X11; Linux x86_64" on Linux and
// the Steam Deck); the backend tells the same apart on its own side (backend/platform.lua).
export const onLinux = (): boolean => /\bLinux\b/.test(navigator.userAgent) && !/\bAndroid\b/.test(navigator.userAgent);

// The separator of folders in a path: "\" on Windows, "/" on Linux
export const pathSeparator = () => (onLinux() ? '/' : '\\');

// The folder part of a program's path
export const folderOf = (path: string) => path.slice(0, path.lastIndexOf(pathSeparator()));

// Where Epic's files are: the Epic Games Launcher's folder on Windows, Heroic's on Linux (as set in the Launchers page)
export const epicFolder = (launchers?: Record<string, { path?: string }>) => (onLinux() ? launchers?.heroic?.path : launchers?.epic?.path) ?? '';
