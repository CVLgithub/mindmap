import { useCallback, useEffect, useState } from 'react';
import {
  getThemePreference,
  setThemePreference,
  type ThemePreference,
} from './storage';

function applyThemeToDom(pref: ThemePreference): void {
  const root = document.documentElement;
  if (pref === 'light' || pref === 'dark') {
    root.setAttribute('data-theme', pref);
  } else {
    root.removeAttribute('data-theme');
  }

  const isDark =
    pref === 'dark' ||
    (pref === 'system' &&
      typeof window.matchMedia === 'function' &&
      window.matchMedia('(prefers-color-scheme: dark)').matches);

  const meta = document.getElementById('mm-theme-color-meta');
  if (meta) {
    meta.setAttribute('content', isDark ? '#131315' : '#f3f3f6');
  }
}

export function useTheme(): {
  theme: ThemePreference;
  setTheme: (next: ThemePreference) => void;
} {
  const [theme, setThemeState] = useState<ThemePreference>(() => getThemePreference());

  useEffect(() => {
    applyThemeToDom(theme);
    if (theme !== 'system' || typeof window.matchMedia !== 'function') return;

    const mql = window.matchMedia('(prefers-color-scheme: dark)');
    const onChange = () => applyThemeToDom('system');
    if (typeof mql.addEventListener === 'function') {
      mql.addEventListener('change', onChange);
      return () => mql.removeEventListener('change', onChange);
    }
    return undefined;
  }, [theme]);

  const setTheme = useCallback((next: ThemePreference) => {
    setThemePreference(next);
    setThemeState(next);
    applyThemeToDom(next);
  }, []);

  return { theme, setTheme };
}
