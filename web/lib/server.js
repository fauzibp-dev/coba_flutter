import "server-only";
import {randomUUID} from "node:crypto";
import {proofType,MAX_PROOF_BYTES} from "./payment-proof.mjs";
import { cookies } from "next/headers";
import { cache } from "react";
import { catalogFilters, isAllowed, query, landingKey, landing, id, paymentProofKey, secureMediaUrl } from "./contracts.mjs";
const cookieName="kkmp_session";
export const publicCatalogOnly=()=>process.env.KKMP_PUBLIC_CATALOG_ONLY==="true";
function config(){
 const auth=process.env.KKMP_AUTH_URL, key=process.env.KKMP_AUTH_KEY, gateway=process.env.KKMP_RELEASE_API_URL||process.env.KKMP_API_URL;
 if(!auth||!key||!gateway||![auth,gateway].every(x=>{try{return new URL(x).protocol==="https:"}catch{return false}}))throw Error("Konfigurasi server belum lengkap.");
 return {auth:auth.replace(/\/$/,""),gateway:gateway.replace(/\/$/,""),key};
}
async function request(url,options={}){
 const res=await fetch(url,{...options,cache:"no-store",redirect:"error",signal:AbortSignal.timeout(15000)});
 const body=await res.text();
 if(!res.ok)throw Error(res.status===401?"Sesi tidak valid. Masuk kembali.":res.status===403?"Akses ditolak.":"Permintaan gagal ("+res.status+"). Periksa input atau hubungi admin.");
 return body?JSON.parse(body):null;
}
export async function signIn(email,password){
 if(publicCatalogOnly())throw Error("Portal ini menyediakan informasi dan katalog koperasi.");
 const {auth,key}=config();
 const data=await request(auth+"/auth/v1/token?grant_type=password",{method:"POST",headers:{apikey:key,"content-type":"application/json"},body:JSON.stringify({email,password})});
 if(!isAllowed(data?.user?.id,process.env.KKMP_ALLOWED_USER_IDS)||!data.access_token)throw Error("Akun tidak diizinkan untuk preview internal.");
 (await cookies()).set(cookieName,data.access_token,{httpOnly:true,secure:process.env.NODE_ENV==="production",sameSite:"lax",path:"/",maxAge:Math.min(Number(data.expires_in)||3600,3600)});
}
export async function signOut(){
 // Do not revoke the other Android sessions. Only remove this browser's cookie.
 (await cookies()).delete(cookieName);
}
export const session=cache(async()=>{
 if(publicCatalogOnly())return null;
 const token=(await cookies()).get(cookieName)?.value;if(!token)return null;
 try{
  const {auth,key}=config();const user=await request(auth+"/auth/v1/user",{headers:{apikey:key,authorization:"Bearer "+token}});
  if(!isAllowed(user?.id,process.env.KKMP_ALLOWED_USER_IDS))return null;
  return {id:user.id,email:user.email,token};
 }catch{return null;}
});
export async function api(path,{method="GET",body,prefer}={}){
 const user=await session();if(!user)throw Error("Silakan masuk.");
 const {gateway}=config();
 return request(gateway+"/rest/v1/"+path,{method,headers:{authorization:"Bearer "+user.token,"content-type":"application/json",...(prefer?{prefer}:{})},...(body===undefined?{}:{body:JSON.stringify(body)})});
}
export const rpc=(name,body={})=>api("rpc/"+name,{method:"POST",body});
export const roles=cache(async()=>{
 const user=await session();if(!user)return {superAdmin:false,members:[]};
 const [superAdmin,members]=await Promise.all([rpc("is_platform_super_admin"),api(query("store_members",{select:"store_id,role",user_id:"eq."+user.id}))]);
 return {superAdmin:superAdmin===true,members:members||[]};
});
export async function requireAdmin(){const r=await roles();if(!r.superAdmin)throw Error("Hanya Super Admin.");return r;}
export async function requireStaff(store){const r=await roles();if(!r.superAdmin&&!r.members.some(m=>m.store_id===store))throw Error("Akses toko ditolak.");return r;}
export async function getLanding(){const r=await roles();if(!r.superAdmin){const published=await publicRpc("kkmp_cms_public_v1").catch(()=>null);return landing(published);}const rows=await api(query("app_settings",{select:"value",key:"eq."+landingKey,limit:"1"}));return landing(rows?.[0]?.value);}

// Fetch proof path via RLS, then let gateway re-check resource-level permissions.
// No file URL or storage credentials are returned to the page.
export async function paymentProofUrl(proofId){
 const user=await session();if(!user)throw Error("Silakan masuk.");
 const rows=await api(query("manual_payment_proofs",{select:"id,order_id,user_id,proof_path",id:"eq."+id(proofId),limit:"1"}));const proof=rows?.[0];if(!proof)throw Error("Berkas tidak ditemukan atau akses ditolak.");
 const keyPath=paymentProofKey(proof.proof_path,proof.user_id,proof.order_id);const {gateway,auth,key}=config();
 const headers={authorization:"Bearer "+user.token};
 const res=await fetch(gateway+"/media/v1/sign/payment-proofs/"+keyPath,{headers,cache:"no-store",redirect:"error",signal:AbortSignal.timeout(15000)});
 if(res.ok){const body=await res.json();return secureMediaUrl(body.url);}
 if(res.status!==404)throw Error("Berkas tidak dapat dibuka.");
 const error=await res.json().catch(()=>null);if(error?.code!=="LEGACY_MEDIA")throw Error("Berkas tidak ditemukan.");
 const legacy=await request(auth+"/storage/v1/object/sign/payment-proofs/"+keyPath,{method:"POST",headers:{...headers,apikey:key,"content-type":"application/json"},body:JSON.stringify({expiresIn:900})});
 const signed=legacy?.signedURL??legacy?.signedUrl;if(typeof signed!=="string")throw Error("Berkas tidak tersedia.");
 // Supabase Storage returns /object/sign/...; keep fallback on the configured Auth origin.
 const base=new URL(auth);const url=new URL(signed.startsWith("/object/")?"/storage/v1"+signed:signed,base);if(url.origin!==base.origin||!url.pathname.startsWith("/storage/v1/object/sign/payment-proofs/"))throw Error("Tautan berkas tidak valid.");
 return secureMediaUrl(url.href);
}

export const publicSiteEnabled=()=>process.env.KKMP_PUBLIC_SITE_ENABLED==="true";
const publicProductFields="id,name,price,unit,category_id,short_description,description,product_images(image_url,is_primary,sort_order)";
async function readPublicCatalogue(table,params){
 const {auth}=config();
 const key=process.env.KKMP_PUBLIC_CATALOG_KEY;
 if(!key)throw Error("Konfigurasi katalog belum lengkap.");
 return request(auth+"/rest/v1/"+query(table,params),{headers:{apikey:key}});
}
async function readPublicProducts({p_query,p_category,p_page,p_product}){
 const {params}=catalogFilters({q:p_query,category:p_category,page:p_page});
 const products=await readPublicCatalogue("products",{
  ...params,
  select:publicProductFields,
  and:"(name.not.ilike.Tes Produk)",
  ...(p_product?{id:"eq."+id(p_product),limit:"1",offset:"0"}:{}),
 });
 const cleanDescription=value=>String(value||"").trim().toLowerCase()==="tes produk"?"":value;
 return products.map(product=>({
  ...product,
  description:cleanDescription(product.description),
  short_description:cleanDescription(product.short_description),
 }));
}
export async function publicRpc(name,body={}){
 if(!["kkmp_cms_public_v1","kkmp_web_catalog_v1","kkmp_cms_media_read_v1"].includes(name))throw Error("Invalid public route");
 if(publicCatalogOnly())return name==="kkmp_web_catalog_v1"?readPublicProducts(body):null;
 const {gateway}=config();
 return request(gateway+"/rest/v1/rpc/"+name,{method:"POST",headers:{"content-type":"application/json"},body:JSON.stringify(body)});
}
export async function getPublicLanding(){
 if(!publicSiteEnabled())return null;
 const content=await publicRpc("kkmp_cms_public_v1");
 if(content&&typeof content==="object")return landing(content);
 if(process.env.KKMP_PUBLIC_PROFILE_FALLBACK!=="true")return null;
 return landing({
  description:"Informasi koperasi dan katalog produk dari Kelurahan Kerten, Kecamatan Laweyan, Surakarta.",
  about:"KKMP Kerten adalah Koperasi Kelurahan Merah Putih Kerten di Laweyan, Surakarta. Portal ini menyediakan informasi koperasi dan akses ke katalog produk.",
  vision:"",
  mission:"",
  services:"Lihat katalog dan informasi layanan koperasi.",
 });
}
export async function publicCategories(){
 const params={select:"id,name",is_active:"eq.true",order:"sort_order,name"};
 if(publicCatalogOnly())return readPublicCatalogue("categories",params);
 const {gateway}=config();
 return request(gateway+"/rest/v1/"+query("categories",params));
}

export async function uploadPaymentProof({orderId,file,amount,bank,payer}){const u=await session();if(!u)throw Error("Silakan masuk.");const order=(await api(query("orders",{select:"id,user_id,status,payment_status,payment_method",id:"eq."+id(orderId),user_id:"eq."+u.id,limit:"1"})))?.[0];if(!order||order.payment_method!=="manual_transfer"||order.payment_status!=="pending"||order.status!=="pending_payment")throw Error("Pesanan tidak dapat menerima bukti.");if(!file||typeof file.arrayBuffer!=="function"||file.size>MAX_PROOF_BYTES||file.size<8)throw Error("Pilih bukti maksimal 3 MB.");const bytes=new Uint8Array(await file.arrayBuffer());const type=proofType(bytes,file.type);const path=u.id+"/"+order.id+"/"+randomUUID()+"."+type.ext;const {gateway}=config();await request(gateway+"/media/v1/object/payment-proofs/"+paymentProofKey(path,u.id,order.id),{method:"PUT",headers:{authorization:"Bearer "+u.token,"content-type":type.mime},body:bytes});return rpc("submit_manual_payment_proof",{p_order_id:order.id,p_proof_path:path,p_bank_name:bank||null,p_payer_name:payer||null,p_amount:amount});}

export async function uploadCmsImage(file,alt){await requireAdmin();if(!file||typeof file.arrayBuffer!=="function"||file.size>262144)throw Error("Foto CMS maksimal 256 KiB. Kompres gambar terlebih dahulu.");const bytes=new Uint8Array(await file.arrayBuffer());const type=proofType(bytes,file.type);if(!type.mime.startsWith("image/"))throw Error("Hanya gambar JPG, PNG atau WebP.");return rpc("kkmp_cms_media_add_v1",{p_mime:type.mime,p_alt:alt,p_base64:Buffer.from(bytes).toString("base64")});}
export async function uploadProductImage({store,product,image,file,primary}){const r=await roles();if(!r.superAdmin&&!r.members.some(m=>m.store_id===store&&["owner","admin"].includes(m.role)))throw Error("Akses pengelola ditolak.");const u=await session();if(!u)throw Error("Silakan masuk.");const prod=(await api(query("products",{select:"id,store_id",id:"eq."+id(product),store_id:"eq."+id(store),limit:"1"})))?.[0];if(!prod)throw Error("Produk tidak ditemukan.");if(!file||typeof file.arrayBuffer!=="function"||file.size>MAX_PROOF_BYTES)throw Error("Foto produk maksimal 3 MiB.");const bytes=new Uint8Array(await file.arrayBuffer());const type=proofType(bytes,file.type);if(!type.mime.startsWith("image/"))throw Error("Hanya gambar JPG, PNG atau WebP.");if(image){const row=(await api(query("product_images",{select:"id",id:"eq."+id(image),product_id:"eq."+prod.id,limit:"1"})))?.[0];if(!row)throw Error("Foto tidak ditemukan.");}const {gateway}=config();const path=store+"/"+product+"/"+randomUUID()+"."+type.ext;await request(gateway+"/media/v1/object/product-images/"+path,{method:"PUT",headers:{authorization:"Bearer "+u.token,"content-type":type.mime},body:bytes});const data={image_url:gateway+"/media/v1/public/product-images/"+path,storage_path:path};if(image)await api(query("product_images",{id:"eq."+image,product_id:"eq."+product}),{method:"PATCH",body:data});else await api("product_images",{method:"POST",body:{...data,product_id:product,is_primary:false}});}
