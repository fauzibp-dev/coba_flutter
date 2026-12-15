"use server";
import {redirect} from "next/navigation";
import {revalidatePath} from "next/cache";
import {rpc,requireStaff} from "../../lib/server.js";
import {id} from "../../lib/contracts.mjs";
import {amount} from "../../lib/pos.mjs";
const v=(f,k)=>String(f.get(k)||"");
function integer(v,max){const n=Number(v);if(v===""||!Number.isInteger(n)||n<0||n>max)throw Error("Invalid count");return n;}
async function run(f,fn){let target="/admin/operations";try{const store=id(v(f,"store"));target+="?store="+store;await requireStaff(store);await fn(store);target+="&saved=1";revalidatePath("/admin/operations");}catch{target+=(target.includes("?")?"&":"?")+"operror=1";}redirect(target);}
export async function createPO(f){await run(f,s=>rpc("kkmp_po_create_v1",{p_store_id:s,p_request_id:id(v(f,"request")),p_supplier_id:v(f,"supplier")?id(v(f,"supplier")):null,p_notes:v(f,"notes").slice(0,500)||null}));}
export async function addPOItem(f){await run(f,()=>{const [p,variant=""]=v(f,"product").split(":");const q=integer(v(f,"qty"),100000);if(q<1)throw Error();return rpc("kkmp_po_add_item_v1",{p_purchase_order_id:id(v(f,"po")),p_request_id:id(v(f,"request")),p_product_id:id(p),p_variant_id:variant?id(variant):null,p_quantity:q,p_unit_cost:amount(v(f,"cost"))});});}
export async function orderPO(f){await run(f,()=>rpc("kkmp_po_order_v1",{p_purchase_order_id:id(v(f,"po"))}));}
export async function receivePO(f){await run(f,()=>{const q=integer(v(f,"qty"),100000);if(q<1)throw Error();return rpc("kkmp_po_receive_v2",{p_purchase_order_id:id(v(f,"po")),p_request_id:id(v(f,"request")),p_receipts:[{item_id:id(v(f,"item")),quantity:q}]});});}
export async function createStocktake(f){await run(f,s=>rpc("kkmp_stocktake_create_v2",{p_store_id:s,p_request_id:id(v(f,"request")),p_notes:v(f,"notes").slice(0,500)||null}));}
export async function countStocktake(f){await run(f,()=>rpc("kkmp_stocktake_count_v2",{p_item_id:id(v(f,"item")),p_counted_qty:integer(v(f,"qty"),100000000)}));}
export async function finishStocktake(f){await run(f,()=>rpc("kkmp_stocktake_complete_v2",{p_stocktake_id:id(v(f,"stocktake"))}));}
export async function cancelStocktake(f){await run(f,()=>rpc("kkmp_stocktake_cancel_v2",{p_stocktake_id:id(v(f,"stocktake")),p_note:v(f,"note").slice(0,500)}));}
