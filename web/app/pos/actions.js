"use server";
import {redirect} from "next/navigation";
import {revalidatePath} from "next/cache";
import {rpc,requireStaff} from "../../lib/server.js";
import {id} from "../../lib/contracts.mjs";
import {amount,normalizeItems} from "../../lib/pos.mjs";
const val=(f,k)=>String(f.get(k)||"");
const base=s=>"/admin/pos?store="+encodeURIComponent(s);
async function run(f,fn){let target="/admin/pos";try{const store=id(val(f,"store"));target=base(store);await requireStaff(store);const extra=await fn(store);target+=extra||"&saved=1";revalidatePath("/admin/pos");}catch{target+="&poserror=1";}redirect(target);}
export async function openShift(f){await run(f,async s=>{await rpc("kkmp_pos_open_v1",{p_store_id:s,p_opening_cash:amount(val(f,"opening"))});});}
export async function closeShift(f){await run(f,async()=>{await rpc("kkmp_pos_close_v1",{p_shift_id:id(val(f,"shift")),p_counted_cash:amount(val(f,"counted")),p_note:val(f,"note").slice(0,500)||null});});}
export async function expense(f){await run(f,async()=>{await rpc("kkmp_pos_expense_v1",{p_shift_id:id(val(f,"shift")),p_request_id:id(val(f,"request")),p_amount:amount(val(f,"amount"),true),p_description:val(f,"description").trim().slice(0,500)});});}
export async function setCost(f){await run(f,async s=>{await rpc("kkmp_pos_set_cost_v1",{p_store_id:s,p_product_id:id(val(f,"product")),p_cost:amount(val(f,"cost"))});});}
export async function sell(input){return {ok:false,message:"Preview visual: transaksi tidak disimpan."};}
async function unusedSell(input){try{const store=id(input.store);await requireStaff(store);const method=input.method;if(!["cash","noncash"].includes(method))throw Error();const result=await rpc("kkmp_pos_sale_v1",{p_shift_id:id(input.shift),p_request_id:id(input.request),p_items:normalizeItems(input.items),p_method:method,p_tendered:amount(input.tendered),p_expected_total:amount(input.total,true),p_reference:String(input.reference||"").slice(0,120)||null});revalidatePath("/admin/pos");return {ok:true,id:id(result)};}catch{return {ok:false,message:"Transaksi belum dapat dikonfirmasi. Periksa stok, HPP, nominal atau sesi. Ulangi permintaan yang sama sebelum memulai transaksi baru."};}}
