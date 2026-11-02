FROM node:24-alpine
WORKDIR /app
COPY package.json ./
COPY src ./src
ENV NODE_ENV=production NODE_NO_WARNINGS=1
USER node
HEALTHCHECK --interval=30s --timeout=5s CMD wget -qO- http://127.0.0.1:8100/v1/health || exit 1
CMD ["node", "src/main.js"]
