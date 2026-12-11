# FewChat, self-hosted: the Cloudflare Worker running in workerd via Miniflare. See selfhost/README.md.

# ---- build: bundle the Worker from your fewchat.config.json --------------------------------------------------------
FROM node:22-bookworm-slim AS build
WORKDIR /src
ENV WRANGLER_SEND_METRICS=false CI=1
COPY package.json package-lock.json ./
RUN npm ci --no-audit --no-fund --ignore-scripts
COPY . .
RUN test -f fewchat.config.json || (echo "fewchat.config.json is missing: run selfhost/init.sh first" && exit 1) \
 && node scripts/setup.mjs prepare \
 && node selfhost/build.mjs
# Only Miniflare (and the workerd binary it brings) is needed at runtime, at the version wrangler was built against.
RUN mkdir /rt && cd /rt && echo '{"type":"module","private":true}' > package.json \
 && npm i --no-audit --no-fund "miniflare@$(node -p "require('/src/node_modules/miniflare/package.json').version")"

# ---- runtime ---------------------------------------------------------------------------------------------------------
FROM node:22-bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates tini && rm -rf /var/lib/apt/lists/*
WORKDIR /app
ENV NODE_ENV=production DATA_DIR=/data HOST=0.0.0.0 PORT=8787
COPY --from=build /rt/node_modules ./node_modules
COPY --from=build /rt/package.json ./package.json
COPY --from=build /src/dist/index.js /src/dist/worker.json ./dist/
COPY --from=build /src/schema.sql ./schema.sql
COPY --from=build /src/migrations ./migrations
COPY selfhost/server.mjs ./selfhost/server.mjs
RUN mkdir -p /data && chown node:node /data
USER node
VOLUME /data
EXPOSE 8787
HEALTHCHECK --interval=30s --timeout=5s --start-period=40s --retries=3 \
  CMD node -e "fetch('http://127.0.0.1:8787/privacy').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))"
ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["node", "selfhost/server.mjs"]
