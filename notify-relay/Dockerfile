# syntax=docker/dockerfile:1
# No dependencies: the service is one file on Bun's runtime.
FROM oven/bun:1.4.2-slim

WORKDIR /app
COPY package.json ./
COPY src ./src

ENV NODE_ENV=production \
    PORT=8080

USER bun
EXPOSE 8080
CMD ["bun", "run", "src/index.ts"]
