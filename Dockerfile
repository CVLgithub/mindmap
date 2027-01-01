# syntax=docker/dockerfile:1

# ==============================================================================
# Stage 1: Builder – installiert alle Abhängigkeiten und baut Core, Server & Web
# ==============================================================================
FROM node:22-alpine AS builder

WORKDIR /app

# Nur was die Abhängigkeiten bestimmt, damit eine Änderung am Code sie nicht neu installiert
COPY package*.json tsconfig.base.json ./
COPY packages/core/package.json ./packages/core/package.json
COPY apps/server/package.json ./apps/server/package.json
COPY apps/web/package.json ./apps/web/package.json

# Abhängigkeiten installieren (bevorzugt reproduzierbar via package-lock.json)
RUN npm ci --no-audit --no-fund || npm install --no-audit --no-fund

COPY packages ./packages
COPY apps ./apps

# Alle Workspaces in der richtigen Reihenfolge bauen
RUN npm run build --workspace=packages/core \
    && npm run build --workspace=apps/server \
    && npm run build --workspace=apps/web

# ==============================================================================
# Stage 2: Runner – minimales Produktions-Image ohne Root-Rechte
# ==============================================================================
FROM node:22-alpine AS runner

WORKDIR /app

ENV NODE_ENV=production \
    PORT=8109 \
    HOST=0.0.0.0 \
    DATA_DIR=/data \
    STATIC_DIR=/app/apps/web/dist

# Hinweis zu eigenen CA-Zertifikaten (z. B. Caddy-Stammzertifikat für Paperless):
# NODE_EXTRA_CA_CERTS wird über docker-compose.yml gesetzt, sobald das Zertifikat
# unter /certs/caddy-pi-root.crt eingebunden ist. Ohne Mount startet Node sauber
# ohne Warnung oder Fehler.

# Nur Produktions-Abhängigkeiten für @mindmap/core und @mindmap/server installieren
COPY package.json package-lock.json* ./
COPY packages/core/package.json ./packages/core/package.json
COPY apps/server/package.json ./apps/server/package.json
COPY apps/web/package.json ./apps/web/package.json

RUN (npm ci --omit=dev --workspace=packages/core --workspace=apps/server --no-audit --no-fund \
     || npm install --omit=dev --workspace=packages/core --workspace=apps/server --no-audit --no-fund) \
    && npm cache clean --force \
    && rm -f /app/apps/web/package.json

# Gebaute Artefakte aus dem Builder übernehmen
COPY --from=builder /app/packages/core/dist ./packages/core/dist
COPY --from=builder /app/apps/server/dist ./apps/server/dist
COPY --from=builder /app/apps/web/dist ./apps/web/dist

# Daten- und Zertifikatsverzeichnisse für den Non-Root-User. /app liest er nur
RUN mkdir -p /data /certs \
    && chown node:node /data /certs

USER node

EXPOSE 8109
VOLUME ["/data"]

HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
    CMD wget -qO- http://127.0.0.1:8109/api/health || exit 1

# Ohne Grenze plant Node mit 259 MB Heap, mehr als der Container insgesamt hat (mem_limit 256m). Dann beendet ihn
# der Kernel, bevor Node gründlich aufräumt. Mit größerem mem_limit darf auch dieser Wert steigen
CMD ["node", "--max-old-space-size=160", "apps/server/dist/index.js"]
