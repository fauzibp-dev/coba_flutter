import "server-only";
import {defaults,landing} from "./contracts.mjs";
import {snapshot, snapshotCategories} from "./preview-catalog.mjs";
// VISUAL PREVIEW ONLY. No network, authentication, database or storage writes. Public catalog is a read-only snapshot, admin is synthetic.
const uid=n=>"00000000-0000-4000-8000-"+String(n).padStart(12,"0");
const store={id:uid(1),name:"KKMP Kerten — contoh"};
const user={id:uid(2),email:"demo@example.invalid"};
const now="2026-12-15T04:00:00Z";
const cat=[{id:uid(3),name:"Sembako"},{id:uid(4),name:"Kebutuhan harian"}];
const products=[["Beras 5 kg",75000,28,65000],["Minyak goreng 1 L",18000,42,15000],["Gula pasir 1 kg",17000,35,14000],["Sabun mandi",6500,18,5000]].map(([name,price,qty,cost],i)=>({id:uid(10+i),store_id:store.id,name,price,unit:"pcs",sku:"DEMO-"+(i+1),status:"active",category_id:cat[i===3?1:0].id,is_featured:i===0,description:"Produk contoh untuk peninjauan desain.",short_description:"Data ilustrasi",product_images:[],product_variants:[],inventory:[{id:uid(20+i),available_qty:qty,reserved_qty:0,variant_id:null}],cost}));
const catalog=products.map(p=>({inventory_id:p.inventory[0].id,product_id:p.id,product_name:p.name,variant_name:null,sku:p.sku,barcode:p.sku,price:p.price,available_qty:p.inventory[0].available_qty,has_cost:true,cost_price:p.cost}));
const orders=[{id:uid(31),store_id:store.id,order_number:"DEMO-001",status:"completed",payment_status:"paid",payment_method:"cod",total_amount:75000,created_at:now,order_items:[{product_name:products[0].name,quantity:1,unit_price:75000}],manual_payment_proofs:[]},{id:uid(32),store_id:store.id,order_number:"DEMO-002",status:"pending_payment",payment_status:"pending",payment_method:"manual_transfer",total_amount:36000,created_at:now,order_items:[{product_name:products[1].name,quantity:2,unit_price:18000}],manual_payment_proofs:[{id:uid(33),amount:36000,status:"pending",bank_name:"Bank contoh",payer_name:"Pelanggan contoh",created_at:now}]}];
const supplier={id:uid(41),name:"Pemasok contoh",phone:null,email:null,address:"Data contoh",is_active:true};
const po={id:uid(42),po_number:"PO-DEMO-01",status:"partial",total_cost:300000,created_at:now,notes:"Contoh penerimaan sebagian",supplier_id:supplier.id,purchase_order_items:[{id:uid(43),product_id:products[1].id,quantity:20,received_quantity:10,unit_cost:15000,products:{name:products[1].name}}]};
const st={id:uid(44),status:"counting",created_at:now,stocktake_items:products.map((p,i)=>({id:uid(50+i),system_qty:p.inventory[0].available_qty,counted_qty:i===0?27:null,products:{name:p.name}}))};
const journal=[{id:uid(61),origin:"pos",source_id:uid(70),event_type:"sale",posted_at:now,debit:"cash_drawer",credit:"sales",amount:18000},{id:uid(62),origin:"pos",source_id:uid(70),event_type:"sale",posted_at:now,debit:"cogs",credit:"inventory",amount:15000},{id:uid(63),origin:"marketplace",source_id:orders[0].id,event_type:"completion",posted_at:now,debit:"accounts_receivable",credit:"sales",amount:75000},{id:uid(64),origin:"marketplace",source_id:orders[0].id,event_type:"payment",posted_at:now,debit:"cod_clearing",credit:"accounts_receivable",amount:75000},{id:uid(65),origin:"marketplace",source_id:orders[0].id,event_type:"completion",posted_at:now,debit:"cogs",credit:"inventory",amount:65000}];
const pos={sales:18000,cogs:15000,expense:0,cash_in:18000,noncash_in:0,journal:journal.filter(x=>x.origin==="pos"),count:2,closed_shifts:[]};
const accounts=Object.values(journal.reduce((a,x)=>{for(const [name,side] of [[x.debit,"debit"],[x.credit,"credit"]]){a[name]??={account:name,debit:0,credit:0};a[name][side]+=x.amount;}return a;},{}));
const readOnly=()=>{throw Error("Preview visual: perubahan dan transaksi dinonaktifkan.");};
export const signIn=async()=>readOnly(),signOut=async()=>{},session=async()=>user,roles=async()=>({superAdmin:true,members:[{store_id:store.id,role:"owner"}]}),requireAdmin=async()=>readOnly(),requireStaff=async()=>readOnly(),paymentProofUrl=async()=>readOnly(),uploadPaymentProof=async()=>readOnly();
export const getLanding=async()=>landing(defaults),publicSiteEnabled=()=>true,getPublicLanding=getLanding,publicCategories=async()=>snapshotCategories;
function filter(list,params){const wanted=params.get("id");return wanted?.startsWith("eq.")?list.filter(x=>x.id===wanted.slice(3)):list;}
export async function api(path,{method="GET"}={}){if(method!=="GET")return readOnly();const [table,q]=path.split("?");const p=new URLSearchParams(q);const tables={stores:[store],products,categories:cat,orders,purchase_orders:[po],stocktakes:[st],suppliers:[supplier],carts:[{id:uid(80)}],addresses:[{id:uid(81),label:"Contoh",recipient_name:"Pelanggan contoh",city:"Surakarta"}],cart_items:[{id:uid(82),quantity:1,products:{name:products[0].name,price:75000}}]};return filter(tables[table]||[],p);}
export async function rpc(name,args={}){switch(name){
case "superadmin_list_stores":return [store];
case "superadmin_list_orders":return orders;
case "superadmin_dashboard":return {pesanan_contoh:2,produk_contoh:4};
case "superadmin_list_users":return [{user_id:user.id,email:user.email,full_name:"Akun demo",is_super_admin:true,memberships:[{role:"owner"}]}];
case "superadmin_audit_logs":return [{id:uid(85),created_at:now,actor_email:user.email,action:"demo_read",entity_type:"preview",store_name:store.name}];
case "kkmp_web_catalog_v1":return args.p_product_id?products.filter(x=>x.id===args.p_product_id):products;
case "kkmp_warehouse_products_v1":return products;
case "kkmp_cms_media_list_v1":return [];
case "kkmp_cms_media_read_v1":return null;
case "kkmp_cms_admin_v1":return {published:null,revisions:[{id:uid(86),created_at:now,title:"Draf contoh"}]};
case "kkmp_pos_catalog_v1":return catalog;
case "kkmp_pos_state_v1":return {manager:true,shift:{id:uid(87),opened_at:now,opening_cash:100000,expected_cash:118000},recent:[{id:uid(70),created_at:now,method:"cash",total:18000}]};
case "kkmp_pos_report_v1":return pos;
case "kkmp_pos_receipt_v1":return {id:uid(70),store_name:store.name,created_at:now,items:[{name:products[1].name,qty:1,price:18000}],total:18000,method:"cash",tendered:20000,change:2000};
case "kkmp_finance_reconciliation_v1":return {pos,online_payments:[{method:"cod",payment_count:1,amount:75000}],online_refunds:0,online_orders:[{status:"completed",payment_status:"paid",order_count:1,amount:75000},{status:"pending_payment",payment_status:"pending",order_count:1,amount:36000}],exceptions:{paid_order_without_paid_timestamp:0,refunded_order_without_completed_refund:0,multiple_paid_payment_records:0,online_items_without_historical_hpp:0}};
case "kkmp_finance_journal_v1":return {legacy_orders:0,debit_total:248000,credit_total:248000,issue_count:0,accounts,journal,count:journal.length,issues:[]};
case "quote_checkout_v2":return {subtotal:75000,discount:0,shipping:0,total:75000};
default:return readOnly();}}
export async function publicRpc(name,args={}){if(name==="kkmp_cms_public_v1")return getLanding();if(name==="kkmp_cms_media_read_v1")return null;if(name!=="kkmp_web_catalog_v1")return readOnly();return snapshot.filter(p=>(!args.p_product||p.id===args.p_product)&&(!args.p_category||p.category_id===args.p_category)&&(!args.p_query||p.name.toLowerCase().includes(String(args.p_query).toLowerCase()))).slice((Number(args.p_page||1)-1)*24,(Number(args.p_page||1)-1)*24+25);}
export const uploadCmsImage=async()=>readOnly(),uploadProductImage=async()=>readOnly();
