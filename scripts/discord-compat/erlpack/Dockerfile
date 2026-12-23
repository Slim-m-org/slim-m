# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
# Node 18, since erlpack does not build on a newer one.
FROM node:18-bookworm AS build
WORKDIR /bot
COPY package.json package-lock.json ./
# Only erlpack is built, the package this check is about.
RUN npm ci --ignore-scripts --no-audit --no-fund && npm rebuild erlpack

FROM node:18-bookworm-slim
WORKDIR /bot
COPY --from=build /bot/node_modules ./node_modules
COPY *.js ./
USER node
CMD ["node", "terms.js"]
