# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
FROM node:22-alpine
WORKDIR /bot
COPY package.json ./
RUN npm install --ignore-scripts --no-audit --no-fund --omit=optional
COPY bot.js layouts.js ./
USER node
CMD ["node", "bot.js"]
