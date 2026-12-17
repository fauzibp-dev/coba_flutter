"use server";

import {randomUUID} from "node:crypto";
import {redirect} from "next/navigation";
import {revalidatePath} from "next/cache";
import {api,rpc,session,storefrontEnabled,registerShopCustomer,uploadShopProof,requireAdmin} from "../lib/server.js";
import {guestCart,writeGuestCart,storefrontProducts,mergeGuestCart} from "../lib/storefront.js";
import {id,choice,query,shippingMethods,paymentMethods} from "../lib/contracts.mjs";
import {MAX_GUEST_LINES,asRows,buyOptions,cartKey,shopQuantity,shopReturn,normalizedPhone} from "../lib/storefront.mjs";
import {amount} from "../lib/pos.mjs";

const field=(f,key,max=500)=>String(f.get(key)??"").trim().slice(0,max);
const message=error=>error instanceof Error?error.message:"Permintaan gagal. Silakan coba lagi.";
const errorPath=(path,error)=>path+(path.includes("?")?"&":"?")+"error="+encodeURIComponent(message(error));
function required(f,key,label,max){
 const value=field(f,key,max);
 if(!value)throw Error(label+" wajib diisi.");
 return value;
}
function openShop(){
 if(!storefrontEnabled())throw Error("Belanja web sedang tidak tersedia.");
}
async function buyer(){
 openShop();
 const user=await session();
 if(!user)throw Error("Masuk ke akun koperasi untuk melanjutkan.");
 return user;
}

export async function shopAddItem(f){
 let target="/cart";
 try{
  openShop();
  const product_id=id(f.get("product"));
  const variant_id=f.get("variant")?id(f.get("variant")):null;
  const quantity=shopQuantity(f.get("quantity"));
  const request_id=id(f.get("request"));
  const user=await session();
  if(user){
   await rpc("kkmp_web_merge_cart_v1",{p_request_id:request_id,p_items:[{product_id,variant_id,quantity}]});
  }else{
   const items=(await guestCart())?.items??[];
   const ids=[...new Set([product_id,...items.map(item=>item.product_id)])];
   const products=asRows(await storefrontProducts({p_ids:ids}));
   const product=products.find(item=>item.id===product_id);
   const option=product&&buyOptions(product).find(item=>item.id===variant_id);
   const index=items.findIndex(item=>cartKey(item.product_id,item.variant_id)===cartKey(product_id,variant_id));
   const total=quantity+(index<0?0:items[index].quantity);
   if(!option||total>option.stock)throw Error("Stok produk tidak mencukupi.");
   if(products.some(item=>item.store_id!==product.store_id))throw Error("Selesaikan keranjang toko sebelumnya terlebih dahulu.");
   if(index<0){
    if(items.length>=MAX_GUEST_LINES)throw Error("Jumlah jenis barang di keranjang sudah mencapai batas.");
    items.push({product_id,variant_id,quantity});
   }else items[index]={...items[index],quantity:total};
   await writeGuestCart(items);
  }
  revalidatePath("/","layout");
  target=f.get("intent")==="buy"?(user?"/checkout":"/login?next=%2Fcheckout"):"/cart?added=1";
 }catch(error){
  target=errorPath(shopReturn(f.get("return_to"),"/marketplace"),error);
 }
 redirect(target);
}

export async function shopChangeItem(f){
 let target="/cart";
 try{
  openShop();
  const qty=f.get("intent")==="remove"?0:shopQuantity(f.get("quantity"),{allowZero:true});
  const user=await session();
  if(user&&f.get("guest")!=="1"){
   await rpc("set_cart_quantity",{p_item_id:id(f.get("item")),p_quantity:qty});
  }else{
   const product_id=id(f.get("product"));
   const variant_id=f.get("variant")?id(f.get("variant")):null;
   const key=cartKey(product_id,variant_id);
   const items=(await guestCart())?.items??[];
   const current=items.find(item=>cartKey(item.product_id,item.variant_id)===key);
   if(qty>0&&current){
    const product=asRows(await storefrontProducts({p_product:product_id}))[0];
    const option=product&&buyOptions(product).find(item=>item.id===variant_id);
    if(!option||qty>option.stock)throw Error("Stok produk tidak mencukupi.");
    current.quantity=qty;
    await writeGuestCart(items);
   }else await writeGuestCart(items.filter(item=>cartKey(item.product_id,item.variant_id)!==key));
  }
  revalidatePath("/","layout");
 }catch(error){target=errorPath(target,error);}
 redirect(target);
}

export async function shopMergeCart(){
 let target="/cart";
 try{await buyer();await mergeGuestCart();revalidatePath("/","layout");}
 catch(error){target=errorPath(target,error);}
 redirect(target);
}

export async function shopRegister(_previous,f){
 try{
  openShop();
  const email=required(f,"email","Email",254).toLowerCase();
  if(!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email))throw Error("Masukkan email yang valid.");
  const password=String(f.get("password")??"");
  if(password.length<8||password.length>72)throw Error("Pilih kata sandi antara 8 dan 72 karakter.");
  await registerShopCustomer({email,password,name:required(f,"name","Nama",120)});
  return {sent:true,email};
 }catch(error){return {error:message(error)};}
}

export async function shopAddress(f){
 let target="/checkout";
 try{
  const user=await buyer();
  const [row]=await api("addresses",{method:"POST",prefer:"return=representation",body:{
   user_id:user.id,label:field(f,"label",80)||"Alamat pengantaran",recipient_name:required(f,"name","Nama penerima",120),
   phone:normalizedPhone(f.get("phone")),province:required(f,"province","Provinsi",100),
   city:required(f,"city","Kota",100),district:required(f,"district","Kecamatan",100),
   address_line:required(f,"address","Alamat lengkap",500),postal_code:field(f,"postal",10)||null,
  }});
  target="/checkout?address="+encodeURIComponent(id(row.id))+"&shipping=local_delivery";
  revalidatePath("/checkout");
 }catch(error){target=errorPath(target,error);}
 redirect(target);
}

export async function shopQuote(_previous,f){
 try{
  await buyer();
  const shipping=choice(f.get("shipping"),shippingMethods);
  const address=shipping==="local_delivery"?id(f.get("address")):null;
  const voucher=field(f,"voucher",80)||null;
  const quote=await rpc("kkmp_web_quote_checkout_v1",{p_address_id:address,p_shipping_method:shipping,p_voucher_code:voucher});
  if(!quote||typeof quote.review_key!=="string")throw Error("Ringkasan pesanan belum tersedia.");
  return {quote,shipping,address,voucher,request:randomUUID()};
 }catch(error){return {error:message(error)};}
}

export async function shopPlaceOrder(_previous,f){
 let order;
 try{
  await buyer();
  const shipping=choice(f.get("shipping"),shippingMethods);
  order=await rpc("kkmp_web_place_order_v1",{
   p_request_id:id(f.get("request")),p_review_key:required(f,"review","Ringkasan pesanan",32),
   p_address_id:shipping==="local_delivery"?id(f.get("address")):null,
   p_shipping_method:shipping,p_payment_method:choice(f.get("payment"),paymentMethods),
   p_voucher_code:field(f,"voucher",80)||null,p_notes:field(f,"note",500)||null,
   p_contact_name:shipping==="pickup"?required(f,"name","Nama pengambil",120):null,
   p_contact_phone:shipping==="pickup"?normalizedPhone(f.get("phone")):null,
  });
  id(order);
  revalidatePath("/","layout");
 }catch(error){return {error:message(error)};}
 redirect("/orders/"+order+"?created=1");
}

export async function shopPayment(f){
 let target="/orders";
 try{
  await buyer();
  const orderId=id(f.get("order"));
  target="/orders/"+orderId;
  await uploadShopProof({orderId,file:f.get("file"),bank:field(f,"bank",120),payer:required(f,"payer","Nama pengirim",120)});
  revalidatePath(target);
  target+="?proof=1";
 }catch(error){target=errorPath(target,error);}
 redirect(target);
}

export async function shopCancelOrder(f){
 let target="/orders";
 try{
  await buyer();
  const orderId=id(f.get("order"));
  target="/orders/"+orderId;
  await rpc("cancel_my_order",{p_order_id:orderId,p_reason:required(f,"reason","Alasan pembatalan",300)});
  revalidatePath("/","layout");
 }catch(error){target=errorPath(target,error);}
 redirect(target);
}

export async function shopSavePaymentSettings(f){
 let target="/admin/stores";
 try{
  await requireAdmin();
  const store=id(f.get("store"));
  await rpc("kkmp_web_store_payment_v1",{
   p_store_id:store,p_bank_name:field(f,"bank",100)||null,p_account_name:field(f,"holder",150)||null,
   p_account_number:field(f,"account",50).replace(/\s+/g,"")||null,
  });
  revalidatePath("/","layout");
  target+="?saved=1";
 }catch(error){target=errorPath(target,error);}
 redirect(target);
}

export async function shopSaveDeliveryZone(f){
 let target="/admin/stores";
 try{
  await requireAdmin();
  await rpc("kkmp_web_delivery_zone_v1",{
   p_store_id:id(f.get("store")),p_zone_id:f.get("zone")?id(f.get("zone")):null,
   p_name:required(f,"name","Nama area",150),p_city:required(f,"city","Kota",100),
   p_district:field(f,"district",100)||null,p_fee:amount(required(f,"fee","Ongkir",18)),
   p_active:f.get("active")==="on",
  });
  revalidatePath("/","layout");
  target+="?saved=1";
 }catch(error){target=errorPath(target,error);}
 redirect(target);
}
