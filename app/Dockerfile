# node 24: node:22 still bundles cross-spawn 7.0.6 inside npm, which trips the
# CI Trivy gate (CVE-2026-137199, fixable CRITICAL); npm 11.x in node 24 no
# longer ships it.
FROM node:24-alpine

WORKDIR /app

# Copy package.json and package-lock.json
COPY package*.json ./

# Install dependencies from the tracked lockfile so builds are reproducible.
RUN npm ci --omit=dev

# Copy the application files
COPY server.js ./
COPY services/ ./services/
COPY public/ ./public/

# Ensure the public directory exists
RUN mkdir -p /app/public

# Expose the port
EXPOSE 3000

# Start the application
CMD ["node", "server.js"] 