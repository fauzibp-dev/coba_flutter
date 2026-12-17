import { uuid } from "./contracts.mjs";

export const MAX_QTY=99;
export const MAX_GUEST_LINES=20;
export const orderLabels={
 pending_payment:"Menunggu pembayaran",paid:"Pembayaran diterima",confirmed:"Dikonfirmasi",
 processing:"Disiapkan",ready_to_ship:"Siap dikirim atau diambil",shipped:"Dalam pengiriman",
 delivered:"Pesanan diterima",completed:"Selesai",cancel_requested:"Pembatalan diajukan",
 cancelled:"Dibatalkan",refund_pending:"Diproses untuk pengembalian dana",refunded:"Dana dikembalikan",
 return_requested:"Retur diajukan",returned:"Barang dikembalikan",
};

export const asRows=value=>Array.isArray(value)?value:[];
export const cartKey=(product,variant)=>product+":"+(variant??"");
export const shopMoney=value=>new Intl.NumberFormat("id-ID",{
 style:"currency",currency:"IDR",minimumFractionDigits:0,maximumFractionDigits:2,
}).format(Number(value)||0);

export function shopQuantity(value,{allowZero=false}={}){
 const qty=typeof value==="number"?value:/^\d{1,2}$/.test(value??"")?Number(value):NaN;
 if(!Number.isInteger(qty)||qty<(allowZero?0:1)||qty>MAX_QTY)throw Error("Jumlah harus antara "+(allowZero?"0":"1")+" dan 99.");
 return qty;
}

export function available(product,variant=null){
 const record=asRows(product?.inventory).find(row=>(row.variant_id??null)===(variant??null));
 return Math.max(0,Math.min(MAX_QTY,Number(record?.available_qty)||0));
}

export function buyOptions(product){
 const variants=asRows(product?.product_variants).filter(variant=>variant.is_active);
 if(!variants.length)return [{id:null,name:"",price:Number(product.price),stock:available(product)}];
 return variants.map(variant=>({
  id:variant.id,name:variant.name,price:Number(variant.price_override??product.price),stock:available(product,variant.id),
 }));
}

export function shopReturn(value,fallback="/marketplace"){
 if(typeof value!=="string"||value.length>150)return fallback;
 const [root,id,extra]=value.split("/").slice(1);
 if(!value.startsWith("/")||value.includes("\\")||value.includes("?")||value.includes("#")||extra!==undefined)return fallback;
 if(["marketplace","orders"].includes(root)&&(!id||uuid.test(id)))return id?"/"+root+"/"+id:"/"+root;
 if(root==="admin"&&(!id||["pos","finance","orders","products","payments","operations","returns","stores","cms","users","audit"].includes(id)))return id?"/admin/"+id:"/admin";
 if(["cart","checkout"].includes(root)&&!id)return "/"+root;
 return fallback;
}

export function parseGuestCart(raw){
 try{
  const value=JSON.parse(raw??"null");
  if(!uuid.test(value?.request_id??"")||!Array.isArray(value.items)||value.items.length>MAX_GUEST_LINES)return null;
  const keys=new Set();
  for(const item of value.items){
   if(!uuid.test(item?.product_id??"")||!(item.variant_id===null||uuid.test(item.variant_id)))return null;
   if(typeof item.quantity!=="number")return null;
   shopQuantity(item.quantity);
   const key=cartKey(item.product_id,item.variant_id);
   if(keys.has(key))return null;
   keys.add(key);
  }
  return {request_id:value.request_id,items:value.items.map(({product_id,variant_id,quantity})=>({product_id,variant_id,quantity}))};
 }catch{return null;}
}

export function normalizedPhone(value){
 const phone=String(value??"").trim().replace(/[().\s-]/g,"");
 if(!/^\+?\d{8,16}$/.test(phone))throw Error("Masukkan nomor telepon yang valid.");
 return phone;
}

export function orderDate(value){
 return value?new Intl.DateTimeFormat("id-ID",{dateStyle:"medium",timeStyle:"short",timeZone:"Asia/Jakarta"}).format(new Date(value)):"—";
}
