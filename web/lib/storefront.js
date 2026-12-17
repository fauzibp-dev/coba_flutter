import "server-only";
import {randomUUID} from "node:crypto";
import {cookies} from "next/headers";
import {api,rpc,publicRpc,session,storefrontEnabled} from "./server.js";
import {id,query} from "./contracts.mjs";
import {asRows,buyOptions,cartKey,parseGuestCart} from "./storefront.mjs";

const guestCartName="kkmp_basket";
export const storefrontProducts=(params={})=>publicRpc("kkmp_web_catalog_v1",params);
export const shopOptions=store=>publicRpc("kkmp_web_shop_options_v1",{p_store_id:id(store)});
export const guestCart=async()=>parseGuestCart((await cookies()).get(guestCartName)?.value);

export async function writeGuestCart(items){
 const jar=await cookies();
 if(!items.length){jar.delete(guestCartName);return;}
 jar.set(guestCartName,JSON.stringify({request_id:randomUUID(),items}),{
  httpOnly:true,secure:process.env.NODE_ENV==="production",sameSite:"lax",path:"/",maxAge:60*60*24*7,
 });
}

export async function mergeGuestCart(){
 const cart=await guestCart();
 if(!cart?.items.length)return false;
 await rpc("kkmp_web_merge_cart_v1",{p_request_id:cart.request_id,p_items:cart.items});
 (await cookies()).delete(guestCartName);
 return true;
}

async function accountItems(user){
 const cart=(await api(query("carts",{select:"id",user_id:"eq."+user.id,limit:"1"})))?.[0];
 return cart?asRows(await api(query("cart_items",{
  select:"id,product_id,variant_id,quantity",cart_id:"eq."+cart.id,order:"created_at.asc,id.asc",limit:"31",
 }))):[];
}

export async function cartCount(user){
 if(!storefrontEnabled())return 0;
 if(!user)return (await guestCart())?.items.reduce((sum,item)=>sum+item.quantity,0)??0;
 return (await accountItems(user)).reduce((sum,item)=>sum+item.quantity,0);
}

export async function shoppingCart(user){
 const guest=(await guestCart())?.items??[];
 const native=user?await accountItems(user):[];
 const items=user?native:guest;
 const products=new Map();
 const ids=[...new Set([...items,...(user?guest:[])].map(item=>item.product_id))];
 for(let start=0;start<ids.length;start+=30){
  const data=await storefrontProducts({p_ids:ids.slice(start,start+30)});
  for(const product of asRows(data))products.set(product.id,product);
 }
 const enrich=item=>{
  const product=products.get(item.product_id);
  const option=product?buyOptions(product).find(option=>option.id===(item.variant_id??null)):null;
  return {...item,key:cartKey(item.product_id,item.variant_id),product,option,valid:!!option&&option.stock>=item.quantity};
 };
 const lines=items.map(enrich);
 const subtotal=lines.reduce((sum,item)=>sum+(item.valid?item.option.price*item.quantity:0),0);
 const stores=new Set(lines.flatMap(item=>item.product?[item.product.store_id]:[]));
 return {lines,subtotal,storeId:stores.size===1?[...stores][0]:null,canCheckout:lines.length>0&&lines.length<=30&&stores.size===1&&lines.every(item=>item.valid),pending:user?guest.map(enrich):[]};
}

export const customerAddresses=async user=>asRows(await api(query("addresses",{
 select:"id,label,recipient_name,phone,address_line,province,city,district,postal_code",
 user_id:"eq."+user.id,order:"is_default.desc,created_at.desc",limit:"30",
})));

export const customerOrders=async(user,page)=>asRows(await api(query("orders",{
 select:"id,order_number,store_id,status,payment_status,payment_method,shipping_method,total_amount,created_at,stores(name),order_items(id,product_name,quantity)",
 user_id:"eq."+user.id,order:"created_at.desc,id.asc",limit:"21",offset:String((page-1)*20),
})));

export const customerOrder=async(user,orderId)=>(await api(query("orders",{
 select:"id,order_number,store_id,status,payment_status,payment_method,shipping_method,subtotal,discount_amount,shipping_cost,total_amount,payment_due_at,created_at,address_snapshot,customer_notes,stores(name,address),order_items(id,product_name,variant_name,quantity,unit_price,subtotal),order_status_history(id,status,created_at),manual_payment_proofs(id,status,created_at,admin_note)",
 user_id:"eq."+user.id,id:"eq."+id(orderId),limit:"1",
})))?.[0];
