import "server-only";
import {createHash,randomUUID} from "node:crypto";
import {proofType,MAX_PROOF_BYTES} from "./payment-proof.mjs";
import { cookies } from "next/headers";
import { cache } from "react";
import { catalogFilters, isAllowed, query, landingKey, landing, id, paymentProofKey, secureMediaUrl } from "./contracts.mjs";
const cookieName = "kkmp_session";
export const publicCatalogOnly = () => process.env.KKMP_PUBLIC_CATALOG_ONLY === "true";
export const operationalAdmin = () => publicCatalogOnly() && process.env.KKMP_OPERATIONAL_ADMIN_ENABLED === "true";
export const storefrontEnabled = () => operationalAdmin() && process.env.KKMP_WEB_CHECKOUT_ENABLED === "true";
export const adminLoginEnabled = () => !publicCatalogOnly() || operationalAdmin();

function httpsOrigin(value) {
 try {
  const url = new URL(value);
  if (url.protocol === "https:" && !url.username && !url.password && url.pathname === "/" && !url.search && !url.hash) return url.origin;
 } catch {}
 throw Error("Konfigurasi server belum lengkap.");
}

function config() {
 const auth = httpsOrigin(process.env.KKMP_AUTH_URL);
 if (operationalAdmin()) {
  const key = process.env.KKMP_PUBLIC_CATALOG_KEY;
  if (!key) throw Error("Konfigurasi akses Supabase belum lengkap.");
  return { auth, key, gateway: auth };
 }
 const key = process.env.KKMP_AUTH_KEY;
 const gateway = httpsOrigin(process.env.KKMP_RELEASE_API_URL || process.env.KKMP_API_URL);
 if (!key) throw Error("Konfigurasi server belum lengkap.");
 return { auth, key, gateway };
}

async function request(url, options = {}) {
 const res = await fetch(url, { ...options, cache: "no-store", redirect: "error", signal: AbortSignal.timeout(15000) });
 const body = await res.text();
 if (!res.ok) {
  let detail;
  try{detail=JSON.parse(body);}catch{}
  const message=String(detail?.message??"");
  const known=[
   [/Checkout quote changed/,"Isi keranjang atau total berubah. Periksa kembali ringkasannya."],
   [/Stock not enough/,"Stok berubah. Periksa jumlah barang di keranjang."],
   [/Product unavailable|Product or variant unavailable|Variant unavailable|Stock not found/,"Produk atau varian sudah tidak tersedia."],
   [/Cart contains another store|Multi-store checkout/,"Selesaikan keranjang toko sebelumnya sebelum menambah barang dari toko lain."],
   [/Cart is empty/,"Keranjang kosong."],
   [/Cart item limit|Invalid cart quantity/,"Jumlah barang melampaui batas keranjang."],
   [/Delivery outside service area|Delivery address required|Address not found/,"Alamat berada di luar area pengantaran atau belum dipilih."],
   [/Voucher|Minimum purchase|Minimum quantity/,"Voucher tidak memenuhi syarat atau sudah tidak berlaku."],
   [/Bank transfer unavailable/,"Rekening transfer belum tersedia. Pilih bayar saat menerima."],
   [/Payment proof awaits review/,"Bukti pembayaran Anda masih diperiksa."],
   [/Payment deadline expired/,"Waktu pembayaran pesanan ini telah berakhir."],
   [/Invalid login credentials|Email not confirmed/,"Periksa email, kata sandi, dan status verifikasi akun."],
   [/email rate limit|over_email_send_rate_limit/i,"Pengiriman email sedang dibatasi. Coba kembali nanti."],
  ].find(([pattern])=>pattern.test(message));
  const error=Error(known?.[1]??(res.status===401?"Sesi tidak valid. Masuk kembali.":res.status===403?"Akses ditolak.":"Permintaan gagal ("+res.status+"). Silakan coba lagi."));
  error.status=res.status;
  error.code=detail?.code??detail?.error;
  throw error;
 }
 return body ? JSON.parse(body) : null;
}

function rest(path, token, { method = "GET", body, prefer } = {}) {
 const { gateway, key } = config();
 return request(gateway + "/rest/v1/" + path, {
  method,
  headers: {
   ...(operationalAdmin() ? { apikey: key } : {}),
   authorization: "Bearer " + token,
   "content-type": "application/json",
   ...(prefer ? { prefer } : {}),
  },
  ...(body === undefined ? {} : { body: JSON.stringify(body) }),
 });
}

async function accessRoles(userId, token) {
 const [superAdmin, result] = await Promise.all([
  rest("rpc/is_platform_super_admin", token, { method: "POST", body: {} }),
  rest(query("store_members", { select: "store_id,role", user_id: "eq." + id(userId) }), token),
 ]);
 const members = (Array.isArray(result) ? result : []).filter(member => ["owner", "admin", "staff"].includes(member.role));
 return { superAdmin: superAdmin === true, members };
}

const hasStaffAccess = role => role.superAdmin || role.members.length > 0;

export async function signIn(email, password, {admin=false}={}) {
 if (!adminLoginEnabled()) throw Error("Halaman masuk belum tersedia.");
 const { auth, key } = config();
 const data = await request(auth + "/auth/v1/token?grant_type=password", {
  method: "POST",
  headers: { apikey: key, "content-type": "application/json" },
  body: JSON.stringify({ email, password }),
 });
 const userId = id(data?.user?.id);
 const token = data?.access_token;
 if (typeof token !== "string" || !token) throw Error("Sesi tidak valid.");
 const allowed = operationalAdmin()
  ? (storefrontEnabled()&&!admin&&!data.user?.is_anonymous)||hasStaffAccess(await accessRoles(userId, token))
  : isAllowed(userId, process.env.KKMP_ALLOWED_USER_IDS);
 if (!allowed) throw Error("Akun tidak memiliki akses ke halaman ini.");
 (await cookies()).set(cookieName, token, {
  httpOnly: true, secure: process.env.NODE_ENV === "production", sameSite: "lax", path: "/",
  maxAge: Math.max(1, Math.min(Number(data.expires_in) || 3600, 3600)),
 });
}

export async function signOut() {
 // End only this browser session. Android uses its own cookie-free session.
 (await cookies()).delete(cookieName);
}

export const session = cache(async () => {
 if (!adminLoginEnabled()) return null;
 const token = (await cookies()).get(cookieName)?.value;
 if (!token) return null;
 try {
  const { auth, key } = config();
  const user = await request(auth + "/auth/v1/user", { headers: { apikey: key, authorization: "Bearer " + token } });
  const userId = id(user?.id);
  if (storefrontEnabled()&&!user.is_anonymous)return {id:userId,email:user.email,token};
  if (operationalAdmin()) {
   const access = await accessRoles(userId, token);
   return hasStaffAccess(access) ? { id: userId, email: user.email, token, access } : null;
  }
  return isAllowed(userId, process.env.KKMP_ALLOWED_USER_IDS) ? { id: userId, email: user.email, token } : null;
 } catch {
  return null;
 }
});

export async function api(path, options) {
 const user = await session();
 if (!user) throw Error("Silakan masuk.");
 return rest(path, user.token, options);
}

export const rpc = (name, body = {}) => api("rpc/" + name, { method: "POST", body });
export const roles = cache(async () => {
 const user = await session();
 if (!user) return { superAdmin: false, members: [] };
 return user.access ?? accessRoles(user.id, user.token);
});

export async function requireAdmin() {
 const role = await roles();
 if (!role.superAdmin) throw Error("Hanya Super Admin.");
 return role;
}

export async function requireStaff(store) {
 const role = await roles();
 if (!role.superAdmin && !role.members.some(member => member.store_id === store)) throw Error("Akses toko ditolak.");
 return role;
}

export async function getLanding(){const r=await roles();if(!r.superAdmin){const published=await publicRpc("kkmp_cms_public_v1").catch(()=>null);return landing(published);}const rows=await api(query("app_settings",{select:"value",key:"eq."+landingKey,limit:"1"}));return landing(rows?.[0]?.value);}

// Fetch proof path via RLS, then let gateway re-check resource-level permissions.
// No file URL or storage credentials are returned to the page.
export async function paymentProofUrl(proofId){
 const user=await session();if(!user)throw Error("Silakan masuk.");
 const rows=await api(query("manual_payment_proofs",{select:"id,order_id,user_id,proof_path",id:"eq."+id(proofId),limit:"1"}));const proof=rows?.[0];if(!proof)throw Error("Berkas tidak ditemukan atau akses ditolak.");
 const keyPath=paymentProofKey(proof.proof_path,proof.user_id,proof.order_id);const {gateway,auth,key}=config();
 const headers={authorization:"Bearer "+user.token};
 if (operationalAdmin()) {
  const order = (await api(query("orders", { select:"store_id,user_id", id:"eq."+proof.order_id, limit:"1" })))?.[0];
  if (!order) throw Error("Berkas tidak ditemukan atau akses ditolak.");
  if(!storefrontEnabled()||order.user_id!==user.id)await requireStaff(order.store_id);
 } else {
  const res=await fetch(gateway+"/media/v1/sign/payment-proofs/"+keyPath,{headers,cache:"no-store",redirect:"error",signal:AbortSignal.timeout(15000)});
  if(res.ok){const body=await res.json();return secureMediaUrl(body.url);}
  if(res.status!==404)throw Error("Berkas tidak dapat dibuka.");
  const error=await res.json().catch(()=>null);if(error?.code!=="LEGACY_MEDIA")throw Error("Berkas tidak ditemukan.");
 }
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
 if(!["kkmp_cms_public_v1","kkmp_web_catalog_v1","kkmp_cms_media_read_v1","kkmp_web_shop_options_v1"].includes(name))throw Error("Invalid public route");
 if(name==="kkmp_web_shop_options_v1"&&!storefrontEnabled())return null;
 if(publicCatalogOnly()&&name==="kkmp_web_catalog_v1"&&!storefrontEnabled())return readPublicProducts(body);
 if(storefrontEnabled()&&name==="kkmp_web_catalog_v1")name="kkmp_storefront_products_v1";
 if (publicCatalogOnly() && !operationalAdmin()) return null;
 const { gateway, key } = config();
 return request(gateway + "/rest/v1/rpc/" + name, {
  method: "POST",
  headers: { "content-type": "application/json", ...(operationalAdmin() ? { apikey: key } : {}) },
  body: JSON.stringify(body),
 });
}
export async function getPublicLanding(){
 if(!publicSiteEnabled())return null;
 const content=await publicRpc("kkmp_cms_public_v1").catch(error=>{
  if(process.env.KKMP_PUBLIC_PROFILE_FALLBACK==="true")return null;
  throw error;
 });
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
export async function uploadProductImage({store,product,image,file}){const r=await roles();if(!r.superAdmin&&!r.members.some(m=>m.store_id===store&&["owner","admin"].includes(m.role)))throw Error("Akses pengelola ditolak.");const u=await session();if(!u)throw Error("Silakan masuk.");const prod=(await api(query("products",{select:"id,store_id",id:"eq."+id(product),store_id:"eq."+id(store),limit:"1"})))?.[0];if(!prod)throw Error("Produk tidak ditemukan.");if(!file||typeof file.arrayBuffer!=="function"||file.size>MAX_PROOF_BYTES)throw Error("Foto produk maksimal 3 MiB.");const bytes=new Uint8Array(await file.arrayBuffer());const type=proofType(bytes,file.type);if(!type.mime.startsWith("image/"))throw Error("Hanya gambar JPG, PNG atau WebP.");if(image){const row=(await api(query("product_images",{select:"id",id:"eq."+id(image),product_id:"eq."+prod.id,limit:"1"})))?.[0];if(!row)throw Error("Foto tidak ditemukan.");}const {gateway,auth,key}=config();
 const path=store+"/"+product+"/"+randomUUID()+"."+type.ext;
 const native=operationalAdmin();
 const bucketPath="/product-images/"+path;
 await request(native?auth+"/storage/v1/object"+bucketPath:gateway+"/media/v1/object"+bucketPath,{
  method:native?"POST":"PUT",
  headers:{authorization:"Bearer "+u.token,"content-type":type.mime,...(native?{apikey:key,"x-upsert":"false"}:{})},
  body:bytes,
 });
 const data={image_url:native?auth+"/storage/v1/object/public"+bucketPath:gateway+"/media/v1/public"+bucketPath,storage_path:path};
 if(image)await api(query("product_images",{id:"eq."+image,product_id:"eq."+product}),{method:"PATCH",body:data});else await api("product_images",{method:"POST",body:{...data,product_id:product,is_primary:false}});}

export async function registerShopCustomer({email,password,name}){
 if(!storefrontEnabled())throw Error("Pendaftaran belum tersedia.");
 const {auth,key}=config();
 await request(auth+"/auth/v1/signup",{
  method:"POST",headers:{apikey:key,"content-type":"application/json"},
  body:JSON.stringify({email,password,data:{full_name:name}}),
 });
}

export async function uploadShopProof({orderId,file,bank,payer}){
 if(!storefrontEnabled())throw Error("Layanan pembayaran belum tersedia.");
 const user=await session();
 if(!user)throw Error("Silakan masuk.");
 const order=(await api(query("orders",{
  select:"id,status,payment_status,payment_method,payment_due_at",id:"eq."+id(orderId),user_id:"eq."+user.id,limit:"1",
 })))?.[0];
 if(!order||order.payment_method!=="manual_transfer"||order.payment_status!=="pending"||order.status!=="pending_payment")
  throw Error("Pesanan tidak dapat menerima bukti pembayaran.");
 if(order.payment_due_at&&Date.parse(order.payment_due_at)<Date.now())throw Error("Waktu pembayaran telah berakhir.");
 if(!file||typeof file.arrayBuffer!=="function"||file.size>MAX_PROOF_BYTES||file.size<8)throw Error("Pilih berkas bukti maksimal 3 MB.");
 const bytes=new Uint8Array(await file.arrayBuffer());
 const type=proofType(bytes,file.type);
 const digest=createHash("sha256").update(bytes).digest("hex");
 const path=user.id+"/"+order.id+"/"+digest+"."+type.ext;
 const {auth,key}=config();
 try{
  await request(auth+"/storage/v1/object/payment-proofs/"+paymentProofKey(path,user.id,order.id),{
   method:"POST",headers:{apikey:key,authorization:"Bearer "+user.token,"content-type":type.mime,"x-upsert":"false"},body:bytes,
  });
 }catch(error){
  if(error.status!==409&&error.code!=="ResourceAlreadyExists"&&error.code!=="Duplicate")throw error;
 }
 return rpc("kkmp_web_submit_payment_proof_v1",{p_order_id:order.id,p_proof_path:path,p_bank_name:bank||null,p_payer_name:payer});
}
