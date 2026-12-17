import Link from "next/link";
import { catalogFilters, money, uuid } from "../../lib/contracts.mjs";
import { setOrder } from "../actions.js";
import { Submit } from "./submit.jsx";

const stateNames={
 pending_payment:"Menunggu pembayaran", paid:"Dibayar", confirmed:"Dikonfirmasi",
 processing:"Diproses", ready_to_ship:"Siap dikirim", shipped:"Dalam pengiriman",
 delivered:"Diterima", completed:"Selesai", cancelled:"Dibatalkan",
 refund_pending:"Menunggu pengembalian dana", refunded:"Dana dikembalikan",
};
const transitions={
 pending_payment:["cancelled"],paid:["confirmed","refund_pending"],
 confirmed:["processing","cancelled","refund_pending"],
 processing:["ready_to_ship","cancelled","refund_pending"],
 ready_to_ship:["shipped","cancelled","refund_pending"],
 shipped:["delivered","refund_pending"],delivered:["completed","refund_pending"],
 completed:["refund_pending"],
};
const paymentNames={pending:"Menunggu pembayaran",paid:"Dibayar",cancelled:"Dibatalkan",refunded:"Dana dikembalikan"};
const date=value=>value?new Intl.DateTimeFormat("id-ID",{dateStyle:"medium",timeStyle:"short",timeZone:"Asia/Jakarta"}).format(new Date(value)):"—";
const list=value=>Array.isArray(value)?value:[];

function OrderDetail({order}){
 const states=(transitions[order.status]||[]).filter(status=>
  status==="cancelled"?order.payment_status!=="paid":status!=="refund_pending"||order.payment_status==="paid"
 );
 return <article className="panel">
  <div className="sectionheading"><div><h2>{order.order_number}</h2><small>{date(order.created_at)} · {order.stores?.name}</small></div><strong>{money(order.total_amount)}</strong></div>
  <p>{stateNames[order.status]||order.status} · {paymentNames[order.payment_status]||order.payment_status}</p>
  <p>{order.shipping_method==="pickup"?"Ambil di toko":"Pengantaran lokal"} · {order.payment_method==="manual_transfer"?"Transfer bank":"Bayar di tempat"}</p>
  {order.address_snapshot?.recipient_name&&<p><strong>Penerima </strong>{order.address_snapshot.recipient_name} · {order.address_snapshot.phone}</p>}
  {order.shipping_method==="local_delivery"&&order.address_snapshot?.address_line&&<p><strong>Alamat pengantaran </strong>{[order.address_snapshot.address_line,order.address_snapshot.district,order.address_snapshot.city].filter(Boolean).join(", ")}</p>}
  {order.customer_notes&&<p><strong>Catatan pelanggan </strong>{order.customer_notes}</p>}
  <div className="tablewrap"><table><thead><tr><th>Barang</th><th>Jumlah</th><th>Harga satuan</th><th>Subtotal</th></tr></thead>
   <tbody>{list(order.order_items).map(item=><tr key={item.id}><td>{item.product_name}{item.variant_name&&" · "+item.variant_name}</td><td>{item.quantity}</td><td>{money(item.unit_price)}</td><td>{money(item.subtotal)}</td></tr>)}</tbody>
  </table></div>
  <dl className="metrics"><div><dt>Subtotal</dt><dd>{money(order.subtotal)}</dd></div><div><dt>Diskon</dt><dd>{money(order.discount_amount)}</dd></div><div><dt>Ongkir</dt><dd>{money(order.shipping_cost)}</dd></div></dl>
  {states.length>0&&<form action={setOrder} className="form formgrid">
   <input type="hidden" name="store" value={order.store_id}/><input type="hidden" name="order" value={order.id}/>
   <label>Status berikutnya<select name="status" required defaultValue=""><option value="" disabled>Pilih status</option>{states.map(status=><option key={status} value={status}>{stateNames[status]}</option>)}</select></label>
   <label>Catatan<input name="note" maxLength="500"/></label><Submit>Simpan status</Submit>
  </form>}
  {order.status==="pending_payment"&&order.payment_method==="manual_transfer"&&<Link className="textlink" href="/admin/payments">Periksa bukti transfer →</Link>}
  <details><summary>Riwayat status</summary><ul>{list(order.order_status_history).toSorted((a,b)=>String(b.created_at).localeCompare(String(a.created_at))).map(event=><li key={event.id}>{date(event.created_at)} · {stateNames[event.status]||event.status}{event.note&&" · "+event.note}</li>)}</ul></details>
 </article>;
}

export async function AdminOrders({scoped,search}){
 const {term,page}=catalogFilters(search);
 const status=typeof search.status==="string"&&Object.hasOwn(stateNames,search.status)?search.status:"";
 const orderId=typeof search.order==="string"&&uuid.test(search.order)?search.order:"";
 const size=25;
 const historyFields="id,store_id,order_number,status,payment_method,payment_status,shipping_method,subtotal,discount_amount,shipping_cost,total_amount,customer_notes,address_snapshot,created_at,stores(name),order_items(id,product_name,variant_name,quantity,unit_price,subtotal),order_status_history(id,status,note,created_at)";
 const [records,details]=await Promise.all([
  scoped("orders",{
   select:"id,store_id,order_number,status,payment_status,total_amount,created_at,stores(name)",
   order:"created_at.desc,id.asc",limit:String(size+1),offset:String((page-1)*size),
   ...(term?{order_number:"ilike.*"+term+"*"}:{}),...(status?{status:"eq."+status}:{}),
  }),
  orderId?scoped("orders",{select:historyFields,id:"eq."+orderId,limit:"1"}):[],
 ]);
 const data=list(records);
 const order=list(details)[0];
 const href=(target,detail)=>{
  const params=new URLSearchParams();
  if(term)params.set("q",term);
  if(status)params.set("status",status);
  if(target>1)params.set("page",String(target));
  if(detail)params.set("order",detail);
  return "/admin/orders"+(params.size?"?"+params.toString():"");
 };
 return <>
  <div className="pagehead"><h1>Pesanan</h1><p>Cari pesanan dari web dan Android, lalu perbarui status pemenuhannya.</p></div>
  {search.saved&&<p className="notice" role="status">Status pesanan diperbarui.</p>}
  {order&&<OrderDetail order={order}/>}
  {orderId&&!order&&<p className="notice">Pesanan tidak ditemukan atau di luar cakupan toko Anda.</p>}
  <form className="filters" action="/admin/orders">
   <label>Nomor pesanan<input name="q" defaultValue={term} maxLength="100" placeholder="Cari nomor pesanan"/></label>
   <label>Status<select name="status" defaultValue={status}><option value="">Semua status</option>{Object.entries(stateNames).map(([key,label])=><option value={key} key={key}>{label}</option>)}</select></label>
   <button>Cari</button>
  </form>
  {!data.length?<p className="empty">Tidak ada pesanan pada halaman ini.</p>:<div className="tablewrap"><table>
   <thead><tr><th>Pesanan</th><th>Toko</th><th>Status</th><th>Pembayaran</th><th>Total</th><th>Tanggal</th></tr></thead>
   <tbody>{data.slice(0,size).map(item=><tr key={item.id}>
    <td><Link className="textlink" href={href(page,item.id)}>{item.order_number}</Link></td><td>{item.stores?.name||"—"}</td>
    <td>{stateNames[item.status]||item.status}</td><td>{paymentNames[item.payment_status]||item.payment_status}</td>
    <td>{money(item.total_amount)}</td><td>{date(item.created_at)}</td>
   </tr>)}</tbody>
  </table></div>}
  <nav className="filters" aria-label="Halaman pesanan">
   {page>1&&<Link className="secondary" href={href(page-1)}>Sebelumnya</Link>}
   <span>Halaman {page}</span>
   {data.length>size&&page<1000&&<Link className="secondary" href={href(page+1)}>Berikutnya</Link>}
  </nav>
 </>;
}
