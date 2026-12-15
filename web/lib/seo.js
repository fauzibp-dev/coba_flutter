import "server-only";
import {getPublicLanding,publicRpc,session} from "./server.js";
import {uuid} from "./contracts.mjs";
export const siteOrigin=()=>{try{const u=new URL(process.env.KKMP_SITE_URL||"https://kkmp-web.vercel.app");if(u.protocol==="https:"&&!u.username&&!u.password)return u.origin;}catch{}return "https://kkmp-web.vercel.app";};
export const seoEnabled=()=>process.env.KKMP_SEO_ENABLED==="true"&&process.env.KKMP_PUBLIC_SITE_ENABLED==="true"&&process.env.VERCEL_ENV==="production";
export async function publishedForSeo(){if(!seoEnabled())return null;try{return await getPublicLanding();}catch{return null;}}
const privateMetadata={robots:{index:false,follow:false}};
export async function pageMetadata(slug){if(!seoEnabled()||await session())return privateMetadata;const c=await publishedForSeo();if(!c)return privateMetadata;let title,description,image,kind="website";const path="/"+slug.join("/");
if(!slug.length){title=c.seoTitle||"KKMP Kerten | Koperasi Kelurahan Merah Putih";description=c.seoDescription||c.description;image=c.heroImage?"/api/cms-media/"+c.heroImage:null;}
else if(path==="/marketplace"){title="Marketplace KKMP Kerten";description="Katalog produk Koperasi Kelurahan Merah Putih Kerten.";}
else if(slug[0]==="marketplace"&&slug.length===2&&uuid.test(slug[1])){try{const p=(await publicRpc("kkmp_web_catalog_v1",{p_product:slug[1]}))?.[0];if(!p)return privateMetadata;title=p.name+" | KKMP Kerten";description=p.short_description||p.description||p.name;image=p.product_images?.find(x=>x.is_primary)?.image_url||p.product_images?.[0]?.image_url;}catch{return privateMetadata;}}
else if(path==="/berita"){title="Berita dan kegiatan | KKMP Kerten";description="Informasi dan kegiatan koperasi Kerten.";}
else if(slug[0]==="berita"&&slug.length===2){const n=c.news.find(x=>x.slug===slug[1]);if(!n)return privateMetadata;title=n.title+" | KKMP Kerten";description=n.body.slice(0,160);image=n.image?"/api/cms-media/"+n.image:null;kind="article";}
else return privateMetadata;
return {metadataBase:new URL(siteOrigin()),title,description:String(description).slice(0,250),alternates:{canonical:path},...(!slug.length&&process.env.KKMP_GOOGLE_SITE_VERIFICATION?{verification:{google:process.env.KKMP_GOOGLE_SITE_VERIFICATION}}:{}),robots:{index:true,follow:true},openGraph:{title,description:String(description).slice(0,250),url:path,type:kind,siteName:"KKMP Kerten",images:[image||"/branding/kkmp-kerten.png"]}};}
