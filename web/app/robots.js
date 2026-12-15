import {publishedForSeo,siteOrigin} from "../lib/seo.js";
export const dynamic="force-dynamic";
export default async function robots(){return await publishedForSeo()?{rules:{userAgent:"*",allow:"/",disallow:["/admin","/login","/cart","/orders","/api/payment-proofs"]},sitemap:siteOrigin()+"/sitemap.xml"}:{rules:{userAgent:"*",disallow:"/"}};}
