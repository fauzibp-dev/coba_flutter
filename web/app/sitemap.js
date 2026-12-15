import {publishedForSeo,siteOrigin} from "../lib/seo.js";
import {publicRpc} from "../lib/server.js";
export const dynamic="force-dynamic";
export default async function sitemap(){const c=await publishedForSeo();if(!c)return [];const base=siteOrigin(),paths=["/","/marketplace","/berita",...c.news.map(n=>"/berita/"+n.slug)];try{for(let page=1;page<=100;page++){const rows=await publicRpc("kkmp_web_catalog_v1",{p_page:page});if(!Array.isArray(rows))break;paths.push(...rows.slice(0,24).map(p=>"/marketplace/"+p.id));if(rows.length<=24)break;}}catch{}return [...new Set(paths)].map(path=>({url:base+path}));}
