/** @type {import('next').NextConfig} */
const nextConfig = {
  reactStrictMode: true,
  output: "standalone",
  async rewrites() {
    // In Docker production, BACKEND_URL=http://backend:8000 (internal network).
    // In local dev, falls back to localhost:8000.
    const backendUrl = process.env.BACKEND_URL || "http://localhost:8000";
    return [{ source: "/api/v1/:path*", destination: `${backendUrl}/api/v1/:path*` }];
  },
};

module.exports = nextConfig;
