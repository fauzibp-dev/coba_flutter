export const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export const isAllowed = (id, list) => typeof id === "string" && uuid.test(id) && (list || "").split(",").map(x=>x.trim().toLowerCase()).includes(id.toLowerCase());
export const landingKey = "kkmp_web_landing_v1";
export const defaults = {eyebrow:"Koperasi Merah Putih · Kerten",title:"Bersama membangun ekonomi warga.",description:"Platform koperasi digital yang menghubungkan kebutuhan sehari-hari dengan layanan dan operasional koperasi.",about:"KKMP Kerten mengembangkan layanan koperasi yang terintegrasi melalui Android dan web.",vision:"Ekonomi warga yang mandiri, inklusif, dan berkelanjutan.",contact:"Kerten, Laweyan, Surakarta",mission:"Mendukung kegiatan ekonomi warga melalui layanan koperasi.",services:"Informasi produk, belanja kebutuhan sehari-hari, dan layanan anggota.",hours:"Hubungi pengurus untuk informasi jam layanan."};
export function landing(value) {
  return {...Object.fromEntries(Object.entries(defaults).map(([k,v])=>[k,typeof value?.[k]==="string" ? value[k].slice(0,2000):v])),history:String(value?.history||""),seoTitle:String(value?.seoTitle||""),seoDescription:String(value?.seoDescription||""),heroImage:String(value?.heroImage||""),organization:Array.isArray(value?.organization)?value.organization:[],gallery:Array.isArray(value?.gallery)?value.gallery:[],news:Array.isArray(value?.news)?value.news:[]};
}
export function id(value) {if(typeof value!=="string"||!uuid.test(value))throw Error("ID tidak valid.");return value;}
export function quantity(value){const n=Number(value);if(!Number.isInteger(n)||n<0||n>999)throw Error("Jumlah tidak valid.");return n;}
export function choice(value, allowed){if(!allowed.includes(value))throw Error("Pilihan tidak valid.");return value;}
export function money(v){return new Intl.NumberFormat("id-ID",{style:"currency",currency:"IDR",maximumFractionDigits:0}).format(Number(v)||0);}
export const orderStatuses=["confirmed","processing","ready_to_ship","shipped","delivered","completed","cancelled"];
export const shippingMethods=["pickup","local_delivery"];
export const paymentMethods=["cod","manual_transfer"];
export function query(table,params={}){return table+"?"+new URLSearchParams(params).toString();}

// Apply search and category before pagination; never interpolate raw PostgREST syntax.
export function catalogFilters(search={}) {
 const term=String(search.q||"").normalize("NFKC").replace(/[^\p{L}\p{N}\s-]/gu," ").replace(/\s+/g," ").trim().slice(0,100);
 const cat=typeof search.category==="string"&&uuid.test(search.category)?search.category:"";
 const n=Number(search.page),page=Number.isSafeInteger(n)?Math.max(1,Math.min(n,1000)):1;
 return {term,cat,page,params:{status:"eq.active",order:"created_at.desc,id.asc",limit:"25",offset:String((page-1)*24),...(term?{name:"ilike.*"+term+"*"}:{}),...(cat?{category_id:"eq."+cat}:{})}};
}

export function paymentProofKey(path,user,order){
 if(typeof path!=="string"||!uuid.test(user)||!uuid.test(order))throw Error("Berkas tidak valid.");
 const parts=path.split("/");if(parts.length!==3||parts[0].toLowerCase()!==user.toLowerCase()||parts[1].toLowerCase()!==order.toLowerCase()||!/^[a-z0-9_-]+\.(jpe?g|png|webp|pdf)$/i.test(parts[2]))throw Error("Berkas tidak valid.");
 return parts.map(encodeURIComponent).join("/");
}
export function secureMediaUrl(value){const u=new URL(value);if(u.protocol!=="https:"||u.username||u.password||!u.hostname)throw Error("Tautan berkas tidak valid.");return u.href;}
