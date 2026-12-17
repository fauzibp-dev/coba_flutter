import { api, rpc } from "../../lib/server.js";
import { query, uuid } from "../../lib/contracts.mjs";
import { saveStore, setReturn } from "../actions.js";
import { Submit } from "./submit.jsx";

const rows=value=>Array.isArray(value)?value:[];
const date=value=>value?new Intl.DateTimeFormat("id-ID",{dateStyle:"medium",timeZone:"Asia/Jakarta"}).format(new Date(value)):"—";

function StoreForm({store={}}){
 return <form action={saveStore} className="form formgrid">
  {store.id&&<input type="hidden" name="store" value={store.id}/>}
  <label>Nama toko<input name="name" defaultValue={store.name} maxLength="150" required/></label>
  <label>Slug<input name="slug" defaultValue={store.slug} maxLength="100" pattern="[a-z0-9]+(?:-[a-z0-9]+)*" placeholder="kkmp-kerten" required/></label>
  <label>Telepon<input name="phone" type="tel" defaultValue={store.phone??""} maxLength="40"/></label>
  <label>Alamat<textarea name="address" defaultValue={store.address??""} maxLength="500"/></label>
  <label>Deskripsi<textarea name="description" defaultValue={store.description??""} maxLength="1000"/></label>
  <label className="check"><input type="checkbox" name="active" defaultChecked={store.is_active??true}/>Toko aktif</label>
  <Submit>Simpan toko</Submit>
 </form>;
}

export async function StoresWorkspace({search}){
 const stores=rows(await api(query("stores",{select:"id,name,slug,description,address,phone,is_active",order:"name,id",limit:"200"})));
 return <>
  <div className="pagehead"><h1>Toko</h1><p>Kelola identitas, alamat, dan status toko koperasi.</p></div>
  {search.saved&&<p className="notice" role="status">Profil toko disimpan.</p>}
  <section className="panel"><details><summary>Tambah toko</summary><StoreForm/></details></section>
  {!stores.length&&<p className="empty">Belum ada toko.</p>}
  {stores.map(store=><section className="panel section" key={store.id}>
   <div className="sectionheading"><h2>{store.name}</h2><strong>{store.is_active?"Aktif":"Nonaktif"}</strong></div>
   <p>{store.address||"Alamat belum diisi."}{store.phone&&" · "+store.phone}</p>
   <details><summary>Edit toko</summary><StoreForm store={store}/></details>
  </section>)}
 </>;
}

const returnLabels={
 requested:"Diajukan",reviewing:"Dalam peninjauan",approved:"Disetujui",rejected:"Ditolak",
 item_returning:"Barang dikirim kembali",item_received:"Barang diterima",refunded:"Dana dikembalikan",closed:"Ditutup",
};
const returnFlow={
 requested:["reviewing","approved","rejected"],reviewing:["approved","rejected"],
 approved:["item_returning","item_received"],item_returning:["item_received"],item_received:["refunded"],refunded:["closed"],
};

export async function ReturnsWorkspace({search}){
 const storeId=typeof search.store==="string"&&uuid.test(search.store)?search.store:"";
 const [stores,data]=await Promise.all([rpc("superadmin_list_stores"),rpc("superadmin_list_returns",storeId?{p_store_id:storeId}:{})]);
 const returns=rows(data).slice(0,100);
 return <>
  <div className="pagehead"><h1>Retur & pengembalian dana</h1><p>Periksa pengajuan dan catat penerimaan barang atau pengembalian dana yang sudah dilakukan.</p></div>
  <form className="filters" action="/admin/returns">
   <label>Toko<select defaultValue={storeId} name="store"><option value="">Semua toko</option>{rows(stores).map(store=><option value={store.id} key={store.id}>{store.name}</option>)}</select></label>
   <button>Tampilkan</button>
  </form>
  {search.saved&&<p className="notice" role="status">Status retur disimpan.</p>}
  {!returns.length&&<p className="empty">Belum ada pengajuan retur untuk toko ini.</p>}
  {returns.map(item=>{
   const options=returnFlow[item.status]||[];
   return <article className="panel section" key={item.id}>
    <div className="sectionheading"><div><h2>{item.order_number}</h2><small>{item.store_name} · {date(item.created_at)}</small></div><strong>{returnLabels[item.status]||item.status}</strong></div>
    <p>{item.reason}{item.description&&" · "+item.description}</p>
    {item.customer_email&&<p>{item.customer_email}</p>}
    {options.length>0&&<form action={setReturn} className="form formgrid">
     <input type="hidden" name="return_id" value={item.id}/>
     <label>Status berikutnya<select required name="status" defaultValue=""><option value="" disabled>Pilih status</option>{options.map(option=><option value={option} key={option}>{returnLabels[option]}</option>)}</select></label>
     <label>Catatan<input required name="note" maxLength="500"/></label>
     {options.includes("refunded")&&<label className="check"><input type="checkbox" name="confirmed" required/>Dana pesanan sudah dikembalikan dan diperiksa</label>}
     <Submit>Simpan keputusan</Submit>
    </form>}
   </article>;
  })}
 </>;
}
