export const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
export const isAllowed = (id, list) => typeof id === "string" && uuid.test(id) && (list || "").split(",").map(x=>x.trim().toLowerCase()).includes(id.toLowerCase());
export const landingKey = "kkmp_web_landing_v1";
export const defaults = {eyebrow:"Koperasi Merah Putih · Kerten",title:"Bersama membangun ekonomi warga.",description:"Platform koperasi digital yang menghubungkan kebutuhan sehari-hari dengan layanan dan operasional koperasi.",about:"KKMP Kerten mengembangkan layanan koperasi yang terintegrasi melalui Android dan web.",vision:"Ekonomi warga yang mandiri, inklusif, dan berkelanjutan.",contact:"Kerten, Laweyan, Surakarta"};
export function landing(value) {
  return Object.fromEntries(Object.entries(defaults).map(([k,v])=>[k,typeof value?.[k]==="string" ? value[k].slice(0,2000):v]));
}
export function id(value) {if(typeof value!=="string"||!uuid.test(value))throw Error("ID tidak valid.");return value;}
export function quantity(value){const n=Number(value);if(!Number.isInteger(n)||n<0||n>999)throw Error("Jumlah tidak valid.");return n;}
export function choice(value, allowed){if(!allowed.includes(value))throw Error("Pilihan tidak valid.");return value;}
export function money(v){return new Intl.NumberFormat("id-ID",{style:"currency",currency:"IDR",maximumFractionDigits:0}).format(Number(v)||0);}
export const orderStatuses=["confirmed","processing","ready_to_ship","shipped","delivered","completed","cancelled"];
export const shippingMethods=["pickup","local_delivery"];
export const paymentMethods=["cod","manual_transfer"];
export function query(table,params={}){return table+"?"+new URLSearchParams(params).toString();}
