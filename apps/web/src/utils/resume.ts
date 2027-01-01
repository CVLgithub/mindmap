import { isOnDevice } from '../state/pendingCopies';
import { loadMapList, loadResume, type ResumePoint } from '../state/storage';
import { backStack } from './backStack';
import { pageOf } from './routes';
import { isMobileLayout } from './screen';

const RESUME_MS = 30 * 60 * 1000;

export const canResume = (point: ResumePoint | null, now: number): point is ResumePoint =>
  point !== null && now >= point.at && now - point.at < RESUME_MS;

/** Started from the icon on the home screen, not in a browser tab. */
function isInstalled(): boolean {
  return (
    (navigator as { standalone?: boolean }).standalone === true ||
    window.matchMedia('(display-mode: standalone)').matches
  );
}

/**
 * iOS ends apps in the background. On the iPhone the installed app then continues in the map it was
 * left in, with the start page behind it (DESIGN.md §5.1). Call it before the app is rendered.
 */
export function resumeLastMap(): void {
  // Any address, also the one of the start page, is a reload or a link
  if (window.location.hash !== '' || !isInstalled() || !isMobileLayout()) return;
  const point = loadResume();
  if (!canResume(point, Date.now())) return;
  if (!isOnDevice(point.mapId) && !loadMapList()?.some((m) => m.id === point.mapId)) return;
  backStack.openAbove(pageOf('home'), pageOf('map', point.mapId));
}
