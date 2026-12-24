# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
FROM node:22-alpine
WORKDIR /bot
COPY package.json package-lock.json ./
RUN npm ci --ignore-scripts --no-audit --no-fund --omit=optional
COPY *.js ./
USER node
CMD ["node", "bot.js"]
