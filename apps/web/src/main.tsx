import React from 'react';
import ReactDOM from 'react-dom/client';
import 'katex/dist/katex.min.css';
import './styles/tokens.css';
import './styles/app.css';
import { App } from './App';
import { registerServiceWorker } from './serviceWorker';
import { removeOldEntries } from './state/storage';
import { resumeLastMap } from './utils/resume';

removeOldEntries();
resumeLastMap();

const rootEl = document.getElementById('root');
if (rootEl) {
  ReactDOM.createRoot(rootEl).render(
    <React.StrictMode>
      <App />
    </React.StrictMode>,
  );
}

registerServiceWorker();
