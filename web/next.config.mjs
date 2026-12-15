export default {
  poweredByHeader: false,
  experimental: { serverActions: { bodySizeLimit: "4mb" } },
  images: { unoptimized: true },
  async headers() {
    return [{source:"/:path*",headers:[
      ...(process.env.KKMP_SEO_ENABLED==="true"&&process.env.KKMP_PUBLIC_SITE_ENABLED==="true"&&process.env.VERCEL_ENV==="production"?[]:[{key:"X-Robots-Tag",value:"noindex, nofollow, noarchive"}]),
      {key:"X-Content-Type-Options",value:"nosniff"},
      {key:"Referrer-Policy",value:"no-referrer"},
      {key:"X-Frame-Options",value:"DENY"},
      {key:"Permissions-Policy",value:"camera=(), microphone=(), geolocation=()"}
    ]}];
  }
};