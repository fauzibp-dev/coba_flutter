"use server";
import {redirect} from "next/navigation";
import {revalidatePath} from "next/cache";
import {api,rpc,session,signIn,signOut,operationalAdmin,storefrontEnabled,publicCatalogOnly,requireAdmin,requireStaff,paymentProofUrl,uploadPaymentProof,uploadCmsImage,uploadProductImage} from "../lib/server.js";
import {id,quantity,choice,query,landingKey,defaults,shippingMethods,paymentMethods,orderStatuses} from "../lib/contracts.mjs";
import {mergeGuestCart} from "../lib/storefront.js";
import {shopReturn} from "../lib/storefront.mjs";
import {amount} from "../lib/pos.mjs";
const field=(f,k,max=2000)=>String(f.get(k)||"").trim().slice(0,max);
function required(f,k,max=2000){const x=field(f,k,max);if(!x)throw Error("Lengkapi kolom wajib.");return x;}
async function perform(path,fn){
 let target=path;
 try{if(!(await session()))throw Error("Silakan masuk.");const next=await fn();if(next)target=next;revalidatePath("/", "layout");}
 catch(e){target=path+(path.includes("?")?"&":"?")+"error="+encodeURIComponent(e instanceof Error?e.message:"Permintaan gagal.");}
 redirect(target);
}
export async function login(f){
 const commerce=storefrontEnabled();
 const next=shopReturn(f.get("next"),commerce?"/marketplace":operationalAdmin()?"/admin":"/");
 let failure;
 let pending=false;
 try{
  const password=String(f.get("password")||"");
  if(!password||password.length>4096)throw Error("Kata sandi tidak valid.");
  await signIn(required(f,"email",254),password,{admin:next==="/admin"||next.startsWith("/admin/")});
  if(commerce&&!next.startsWith("/admin")){
   try{await mergeGuestCart();}catch{pending=true;}
  }
 }catch(error){failure=error instanceof Error?error.message:"Login gagal.";
 }
 if(failure)redirect("/login?"+new URLSearchParams({next,error:failure}).toString());
 redirect(pending?"/cart?merge=1":next);
}
export async function logout(){await signOut();redirect("/");}
function allowCustomerCommerce(){
 if(publicCatalogOnly())throw Error("Gunakan aplikasi KKMP Kerten untuk bertransaksi.");
}
export async function addCart(f){await perform("/marketplace",async()=>{allowCustomerCommerce();const q=quantity(f.get("quantity"));if(q<1)throw Error("Jumlah minimal satu.");await rpc("add_to_cart",{p_product_id:id(f.get("product")),p_variant_id:f.get("variant")?id(f.get("variant")):null,p_quantity:q});return "/cart";});}
export async function changeCart(f){await perform("/cart",async()=>{allowCustomerCommerce();await rpc("set_cart_quantity",{p_item_id:id(f.get("item")),p_quantity:quantity(f.get("quantity"))});});}
export async function addAddress(f){await perform("/cart",async()=>{allowCustomerCommerce();const u=await session();await api("addresses",{method:"POST",body:{user_id:u.id,label:required(f,"label",80),recipient_name:required(f,"recipient_name",120),phone:required(f,"phone",40),province:required(f,"province",100),city:required(f,"city",100),district:required(f,"district",100),address_line:required(f,"address_line",500),postal_code:field(f,"postal_code",20)||null,is_default:false}});});}
export async function checkout(f){await perform("/cart",async()=>{allowCustomerCommerce();const args={p_address_id:id(f.get("address")),p_shipping_method:choice(f.get("shipping"),shippingMethods),p_voucher_code:field(f,"voucher",80)||null};
 const order=await rpc("create_checkout_v2",{...args,p_payment_method:choice(f.get("payment"),paymentMethods),p_notes:field(f,"notes",500)||null,p_client_request_id:id(f.get("request_id"))});
 return "/orders?created="+encodeURIComponent(id(order));});}
export async function saveLanding(f){await perform("/admin/cms",async()=>{await requireAdmin();const value={...Object.fromEntries(Object.keys(defaults).map(k=>[k,required(f,k,2000)])),history:field(f,"history",4000),seoTitle:field(f,"seoTitle",100),seoDescription:field(f,"seoDescription",250),heroImage:field(f,"heroImage",36)};for(const k of ["organization","gallery","news"]){const raw=String(f.get(k)||"[]");if(raw.length>320000)throw Error("Konten terlalu besar.");value[k]=JSON.parse(raw);}await rpc("kkmp_cms_save_v1",{p_content:value});return "/admin/cms?saved=1";});}
export async function setOrder(f){await perform("/admin/orders",async()=>{await requireStaff(id(f.get("store")));await rpc(operationalAdmin()?"kkmp_web_order_status_v1":"admin_update_order_status",{p_order_id:id(f.get("order")),p_status:choice(f.get("status"),operationalAdmin()?[...orderStatuses,"refund_pending"]:orderStatuses),p_note:field(f,"note",500)||null});return "/admin/orders?saved=1";});}
export async function saveProduct(f){await perform("/admin/products",async()=>{const store=id(f.get("store"));await requireStaff(store);const price=amount(String(f.get("price")||""),false);await rpc("kkmp_catalog_save_v1",{p_store_id:store,p_request_id:id(f.get("request")),p_product_id:f.get("product")?id(f.get("product")):null,p_name:required(f,"name",200),p_description:field(f,"description",2000),p_price:price,p_category_id:f.get("category")?id(f.get("category")):null,p_sku:field(f,"sku",100)||null,p_status:choice(f.get("status"),operationalAdmin()?["active","draft","inactive","archived"]:["active","draft","archived"]),p_featured:f.get("featured")==="on"});return "/admin/products?store="+encodeURIComponent(store)+"&saved=1";});}
export async function verifyPayment(f){await perform("/admin/payments",async()=>{await requireStaff(id(f.get("store")));const proof=id(f.get("proof")),approved=choice(f.get("decision"),["approve","reject"])==="approve",note=required(f,"note",500);if(approved){if(f.get("confirmed")!=="on")throw Error("Konfirmasi pemeriksaan bukti dan mutasi rekening.");await paymentProofUrl(proof);}await rpc(operationalAdmin()?"kkmp_web_verify_payment_v1":"verify_manual_payment_proof",{p_proof_id:proof,p_approved:approved,p_note:note});return "/admin/payments?saved=1";});}
export async function uploadProof(f){await perform("/orders",async()=>{allowCustomerCommerce();await uploadPaymentProof({orderId:id(f.get("order")),file:f.get("file"),amount:amount(String(f.get("amount")||""),true),bank:field(f,"bank",120),payer:field(f,"payer",120)});return "/orders?proof=1";});}
export async function setMembership(f){await perform("/admin/users",async()=>{await requireAdmin();const u=await session();const target=id(f.get("user"));if(target===u.id)throw Error("Perubahan keanggotaan akun sendiri diblokir di web.");await rpc("superadmin_set_store_member",{p_user_id:target,p_store_id:id(f.get("store")),p_role:choice(f.get("role"),["owner","admin","staff"]),p_enabled:choice(f.get("enabled"),["yes","no"])==="yes"});});}
export async function setPlatformRole(f){await perform("/admin/users",async()=>{await requireAdmin();const u=await session();const target=id(f.get("user"));if(target===u.id)throw Error("Perubahan hak Super Admin akun sendiri diblokir.");await rpc("superadmin_set_platform_admin",{p_user_id:target,p_enabled:choice(f.get("enabled"),["yes","no"])==="yes"});});}

export async function saveSupplier(f){await perform("/admin/operations",async()=>{const store=id(f.get("store"));await requireStaff(store);const email=field(f,"email",254);if(email&&!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email))throw Error("Email pemasok tidak valid.");const body={name:required(f,"name",200),...(f.get("supplier")?{is_active:f.get("active")==="on"}:{}),phone:field(f,"phone",40)||null,email:email||null,address:field(f,"address",500)||null,updated_at:new Date().toISOString()};const supplier=f.get("supplier");if(supplier){const result=await api(query("suppliers",{id:"eq."+id(supplier),store_id:"eq."+store}),{method:"PATCH",prefer:"return=representation",body});if(!Array.isArray(result)||result.length!==1)throw Error("Pemasok tidak ditemukan atau akses ditolak.");}else{await api("suppliers",{method:"POST",body:{...body,store_id:store}});}return "/admin/operations?saved=1";});}

export async function publishLanding(f){await perform("/admin/cms",async()=>{await requireAdmin();await rpc("kkmp_cms_publish_v1",{p_revision_id:id(f.get("revision"))});return "/admin/cms?published=1";});}
export async function unpublishLanding(){await perform("/admin/cms",async()=>{await requireAdmin();await rpc("kkmp_cms_unpublish_v1");return "/admin/cms?unpublished=1";});}

export async function addCmsMedia(f){await perform("/admin/cms",async()=>{await uploadCmsImage(f.get("file"),required(f,"alt",200));return "/admin/cms?media=1";});}
export async function saveProductImage(f){await perform("/admin/products",async()=>{const store=id(f.get("store"));await uploadProductImage({store,product:id(f.get("product")),image:f.get("image")?id(f.get("image")):null,file:f.get("file")});return "/admin/products?store="+store+"&saved=1";});}

export async function setPrimaryImage(f){await perform("/admin/products",async()=>{const store=id(f.get("store"));await rpc("kkmp_product_primary_image_v1",{p_store_id:store,p_product_id:id(f.get("product")),p_image_id:id(f.get("image"))});return "/admin/products?store="+store+"&saved=1";});}

export async function saveCategory(f){await perform("/admin/products",async()=>{const store=id(f.get("store"));await rpc("kkmp_category_save_v1",{p_store_id:store,p_request_id:id(f.get("request")),p_category_id:f.get("category")?id(f.get("category")):null,p_name:required(f,"name",100),p_active:f.get("active")==="on"});return "/admin/products?store="+store+"&saved=1";});}
export async function saveVariant(f){await perform("/admin/products",async()=>{const store=id(f.get("store"));const price=String(f.get("price")||"");const weight=Number(f.get("weight")),sort=Number(f.get("sort"));if(!Number.isInteger(weight)||weight<0||weight>1000000||!Number.isInteger(sort)||sort<0||sort>100000)throw Error("Berat atau urutan tidak valid.");await rpc("kkmp_variant_metadata_v1",{p_store_id:store,p_request_id:id(f.get("request")),p_product_id:id(f.get("product")),p_variant_id:f.get("variant")?id(f.get("variant")):null,p_name:required(f,"name",150),p_sku:field(f,"sku",100),p_barcode:field(f,"barcode",100),p_price:price===""?null:amount(price),p_active:f.get("active")==="on",p_weight:weight,p_sort:sort});return "/admin/products?store="+store+"&saved=1";});}

export async function saveStore(f) {
 await perform("/admin/stores",async()=>{
  await requireAdmin();
  if(!operationalAdmin())throw Error("Pengelolaan toko belum tersedia.");
  const slug=required(f,"slug",100).toLowerCase();
  if(!/^[a-z0-9]+(?:-[a-z0-9]+)*$/.test(slug))throw Error("Slug hanya memakai huruf, angka, dan tanda hubung.");
  await rpc("superadmin_save_store",{
   p_store_id:f.get("store")?id(f.get("store")):null,
   p_name:required(f,"name",150),p_slug:slug,
   p_description:field(f,"description",1000)||null,
   p_address:field(f,"address",500)||null,p_phone:field(f,"phone",40)||null,
   p_is_active:f.get("active")==="on",
  });
  return "/admin/stores?saved=1";
 });
}

export async function setReturn(f) {
 await perform("/admin/returns",async()=>{
  await requireAdmin();
  if(!operationalAdmin())throw Error("Pengelolaan retur belum tersedia.");
  const status=choice(f.get("status"),["reviewing","approved","rejected","item_returning","item_received","refunded","closed"]);
  if(status==="refunded"&&f.get("confirmed")!=="on")throw Error("Konfirmasi bahwa dana sudah dikembalikan.");
  await rpc("kkmp_web_return_status_v1",{
   p_return_id:id(f.get("return_id")),p_status:status,p_note:required(f,"note",500),
  });
  return "/admin/returns?saved=1";
 });
}
