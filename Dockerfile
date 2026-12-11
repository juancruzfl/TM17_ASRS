# syntax=docker/dockerfile:1
# Production image for TM17 ASRS (Next.js 16 + PostgreSQL), used by Railway.

# ---- deps: install all packages (dev deps are needed for the Tailwind/Next build)
FROM node:24-bookworm-slim AS deps
WORKDIR /app
# Build tools in case a native module (e.g. better-sqlite3) has no prebuilt binary
RUN apt-get update && apt-get install -y --no-install-recommends python3 make g++ \
    && rm -rf /var/lib/apt/lists/*
COPY package.json package-lock.json ./
RUN npm ci

# ---- build: compile the Next.js app
FROM node:24-bookworm-slim AS build
WORKDIR /app
ENV NEXT_TELEMETRY_DISABLED=1
# NEXT_PUBLIC_* values are inlined into the client bundle at build time.
# Railway passes service variables to the build when they are declared as ARGs.
ARG NEXT_PUBLIC_APP_URL
ARG NEXT_PUBLIC_BASE_URL
ENV NEXT_PUBLIC_APP_URL=$NEXT_PUBLIC_APP_URL \
    NEXT_PUBLIC_BASE_URL=$NEXT_PUBLIC_BASE_URL
# src/lib/db.js requires DATABASE_URL when modules load. The build never connects,
# so a placeholder is enough here; the real value is supplied at runtime.
ENV DATABASE_URL=postgresql://build:build@localhost:5432/build
COPY --from=deps /app/node_modules ./node_modules
COPY . .
# Turbopack (the Next 16 default) fails on node:worker_threads in this repo,
# so the production build uses the webpack bundler instead.
RUN npx next build --webpack && npm prune --omit=dev

# ---- runtime
FROM node:24-bookworm-slim AS runtime
WORKDIR /app
ENV NODE_ENV=production \
    NEXT_TELEMETRY_DISABLED=1 \
    PORT=3000 \
    HOSTNAME=0.0.0.0
# psql client so the db:* npm scripts can be run from the container if needed
RUN apt-get update && apt-get install -y --no-install-recommends postgresql-client \
    && rm -rf /var/lib/apt/lists/*
COPY --from=build --chown=node:node /app/package.json /app/package-lock.json ./
COPY --from=build --chown=node:node /app/node_modules ./node_modules
COPY --from=build --chown=node:node /app/.next ./.next
COPY --from=build --chown=node:node /app/public ./public
COPY --from=build --chown=node:node /app/next.config.mjs ./
# The PostgreSQL worker thread is loaded from <cwd>/scripts at runtime.
COPY --from=build --chown=node:node /app/scripts ./scripts
COPY --from=build --chown=node:node /app/database ./database
USER node
EXPOSE 3000
# Railway sets PORT; `next start` reads it.
CMD ["sh", "-c", "exec npx next start -H 0.0.0.0 -p ${PORT:-3000}"]
