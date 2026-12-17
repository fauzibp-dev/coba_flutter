import Link from "next/link";
import {randomUUID} from "node:crypto";
import {notFound,redirect} from "next/navigation";
import {api,rpc,session,roles,getLanding,getPublicLanding,publicRpc,publicCategories,publicSiteEnabled,publicCatalogOnly,operationalAdmin,adminLoginEnabled,storefrontEnabled} from "../../lib/server.js";
import {money,query,id,defaults,shippingMethods,orderStatuses} from "../../lib/contracts.mjs";
import * as actions from "../actions.js";
import {Brand,Login,Shell,LandingView,AdminNav,Submit,PublicShell,GraphicIcon} from "../components/interface.jsx";
import {ShopAlert,ShopShell,ShopLogin,ShopCatalog,ShopProduct,ShopCart,ShopCheckout,ShopOrders,ShopOrder} from "../components/storefront.jsx";
import {shopReturn} from "../../lib/storefront.mjs";
import {catalogFilters,uuid} from "../../lib/contracts.mjs";
import {PosWorkspace} from "../components/pos-workspace.jsx";
import {AdminOrders} from "../components/admin-orders.jsx";
import {StoresWorkspace,ReturnsWorkspace} from "../components/admin-settings.jsx";
import {FinanceWorkspace} from "../components/finance-workspace.jsx";
import {OperationsWorkspace} from "../components/operations-workspace.jsx";
import {ProductsWorkspace} from "../components/products-workspace.jsx";
import {ContentEditor} from "../components/content-editor.jsx";
import {News} from "../components/content-sections.jsx";
import {ProductGallery} from "../components/product-gallery.jsx";
import {ProductPhoto} from "../components/product-photo.jsx";
import {Purchase} from "../components/purchase.jsx";
import {StructuredData} from "../components/structured-data.jsx";
import {pageMetadata,siteOrigin,seoEnabled} from "../../lib/seo.js";
export async function generateMetadata({params}){const {slug=[]}=await params;return pageMetadata(slug);}
export const dynamic="force-dynamic";
const rows=x=>Array.isArray(x)?x:[];
const fmt=x=>x==null?"—":typeof x==="boolean"?x?"Ya":"Tidak":typeof x==="object"?"—":String(x);
const date=x=>x?new Date(x).toLocaleDateString("id-ID",{day:"numeric",month:"short",year:"numeric"}):"—";
function ErrorBox({message}){return message?<p role="alert" className="alert">{String(message).slice(0,300)}</p>:null;}
function Head({tag,title,desc}){return <div className="pagehead"><span className="eyebrow">{tag}</span><h1>{title}</h1>{desc&&<p>{desc}</p>}</div>;}
function Empty({text="Belum ada data."}){return <div className="empty">{text}</div>;}
function Table({data,columns,action}){return !data.length?<Empty/>:<div className="tablewrap"><table><thead><tr>{columns.map(([k,l],i)=><th key={k+i}>{l}</th>)}{action&&<th>Tindakan</th>}</tr></thead><tbody>{data.map((x,i)=><tr key={x.id||x.user_id||i}>{columns.map(([k,l,render],i)=><td key={k+i}>{render?render(x[k],x):fmt(x[k])}</td>)}{action&&<td>{action(x)}</td>}</tr>)}</tbody></table></div>;}

function Image({product}){return <ProductPhoto product={product}/>;}
async function Landing({role}){const [content,products]=await Promise.all([getLanding(),publicRpc("kkmp_web_catalog_v1").catch(()=>[])]);return <LandingView content={content} role={role} products={rows(products).slice(0,4)}/>;}
const productFields="id,name,price,unit,short_description,description,category_id,product_images(image_url,is_primary,sort_order),product_variants(id,name,price_override,is_active),inventory(available_qty,variant_id)";
function ProductPurchase({p,guest=false}){if(!guest)return <Purchase key={p.id} product={p}/>;return publicCatalogOnly()?null:<Link className="button" href="/login">Masuk untuk belanja</Link>;}
async function Market({search,guest=false}){const {term,cat,page:current,params}=catalogFilters(search);const [data,categories]=await Promise.all([guest?publicRpc("kkmp_web_catalog_v1",{p_query:term,p_category:cat||null,p_page:current}):api(query("products",{select:productFields,...params})),guest?publicCategories():api(query("categories",{select:"id,name",is_active:"eq.true",order:"sort_order,name"}))]);const products=rows(data).slice(0,24);const href=n=>"/marketplace?"+new URLSearchParams({q:term,category:cat,page:String(n)});return <><Head tag="TOKO KOPERASI" title="Belanja kebutuhan Anda" desc="Temukan produk yang tersedia di koperasi Kerten."/><form className="filters" action="/marketplace"><label>Cari produk<input name="q" placeholder="Nama produk" defaultValue={term}/></label><label>Kategori<select name="category" defaultValue={cat}><option value="">Semua kategori</option>{rows(categories).map(c=><option value={c.id} key={c.id}>{c.name}</option>)}</select></label><button>Cari</button><Link className="secondary" href="/marketplace">Reset</Link></form><nav className="category-rail" aria-label="Kategori produk"><Link className={!cat?"selected":""} href={"/marketplace?"+new URLSearchParams({q:term})}>Semua produk</Link>{rows(categories).map(c=><Link key={c.id} className={cat===c.id?"selected":""} href={"/marketplace?"+new URLSearchParams({q:term,category:c.id})}>{c.name}</Link>)}</nav><div className="catalogline"><span>{products.length} produk di halaman {current}</span>{!publicCatalogOnly()&&<Link href={guest?"/login":"/cart"}>{guest?"Masuk akun":"Lihat keranjang"} →</Link>}</div><div className="grid products">{products.map(p=><article className="product" key={p.id}><Link href={"/marketplace/"+p.id}><Image product={p}/></Link><div className="productbody"><small>{p.unit||"Produk koperasi"}</small><h3><Link href={"/marketplace/"+p.id}>{p.name}</Link></h3><strong className="price">{money(p.price)}</strong>{p.short_description&&<p>{p.short_description}</p>}<Link className="textlink" href={"/marketplace/"+p.id}>Detail produk →</Link><ProductPurchase p={p} guest={guest}/></div></article>)}</div>{!products.length&&<Empty text="Tidak ada produk yang cocok. Coba kata kunci atau kategori lain."/>}<nav className="pagination" aria-label="Halaman katalog">{current>1&&<Link className="secondary" href={href(current-1)}>Sebelumnya</Link>}<span>Halaman {current}</span>{rows(data).length>24&&current<1000&&<Link className="secondary" href={href(current+1)}>Berikutnya</Link>}</nav></>;}
async function ProductDetail({productId,guest=false}){let valid;try{valid=id(productId)}catch{return <Empty text="Produk tidak ditemukan."/>}const data=rows(guest?await publicRpc("kkmp_web_catalog_v1",{p_product:valid}):await api(query("products",{select:productFields,id:"eq."+valid,status:"eq.active",limit:"1"})));const p=data[0];if(!p)return <Empty text="Produk tidak ditemukan."/>;return <><Link className="textlink" href="/marketplace">← Kembali ke katalog</Link><section className="detail"><ProductGallery product={p}/><div><Head tag={p.unit||"Produk koperasi"} title={p.name}/><strong className="price">{money(p.price)}</strong><p className="description">{p.description||p.short_description||"Belum ada deskripsi produk."}</p><ProductPurchase p={p} guest={guest}/></div></section>{guest&&seoEnabled()&&<StructuredData data={{"@context":"https://schema.org","@type":"Product",name:p.name,description:p.description||p.short_description||p.name,image:rows(p.product_images).map(x=>x.image_url).filter(x=>typeof x==="string"&&x.startsWith("https://")),url:siteOrigin()+"/marketplace/"+p.id}}/>}</>;}
async function Cart({user,search}){const [c,addresses]=await Promise.all([api(query("carts",{select:"id",user_id:"eq."+user.id,limit:"1"})),api(query("addresses",{select:"id,label,recipient_name,city,address_line",user_id:"eq."+user.id,order:"is_default.desc,created_at.desc"}))]);const items=c?.[0]?rows(await api(query("cart_items",{select:"id,quantity,products(name,price),product_variants(name,price_override)",cart_id:"eq."+c[0].id}))):[];let quote=null,quoteError=null;let address=String(search.address||""),shipping=String(search.shipping||"pickup"),voucher=String(search.voucher||"").slice(0,80);if(address&&items.length&&rows(addresses).some(a=>a.id===address)&&shippingMethods.includes(shipping)){try{quote=await rpc("quote_checkout_v2",{p_address_id:address,p_shipping_method:shipping,p_voucher_code:voucher||null});}catch(e){quoteError=e.message;}}return <><Head tag="COMMERCE" title="Keranjang & checkout" desc="Harga, voucher, pengiriman dan stok dihitung ulang oleh RPC database."/><Table data={items} columns={[["products","Produk",v=>v?.name],["product_variants","Varian",v=>v?.name||"—"],["quantity","Jumlah"],["products","Harga dasar",(v,x)=>money(x.product_variants?.price_override??v?.price)]]} action={x=><form action={actions.changeCart} className="inline"><input type="hidden" name="item" value={x.id}/><input aria-label="Jumlah" name="quantity" type="number" min="0" max="999" defaultValue={x.quantity}/><button>Ubah</button></form>}/><div className="grid two section"><article><h2>Alamat pengiriman</h2><form action={actions.addAddress} className="form">{[["label","Label"],["recipient_name","Nama penerima"],["phone","Nomor HP"],["province","Provinsi"],["city","Kota"],["district","Kecamatan"],["address_line","Alamat lengkap"],["postal_code","Kode pos"]].map(([k,l])=><label key={k}>{l}<input name={k} required={k!=="postal_code"} defaultValue={k==="province"?"Jawa Tengah":k==="city"?"Surakarta":k==="district"?"Laweyan":""}/></label>)}<button>Simpan alamat</button></form></article><article><h2>Ringkasan transaksi</h2><form className="form" method="get"><label>Alamat<select name="address" required defaultValue={address}><option value="">Pilih alamat</option>{rows(addresses).map(a=><option key={a.id} value={a.id}>{a.label} · {a.recipient_name} · {a.city}</option>)}</select></label><label>Pengiriman<select name="shipping" defaultValue={shipping}><option value="pickup">Ambil di toko</option><option value="local_delivery">Antar lokal</option></select></label><label>Voucher<input name="voucher" defaultValue={voucher}/></label><button disabled={!items.length}>Hitung total</button></form><ErrorBox message={quoteError}/>{quote&&<div className="quote"><p>Subtotal <strong>{money(quote.subtotal)}</strong></p><p>Diskon <strong>{money(quote.discount)}</strong></p><p>Ongkir <strong>{money(quote.shipping)}</strong></p><p>Total <strong>{money(quote.total)}</strong></p><form action={actions.checkout} className="form">{[["address",address],["shipping",shipping],["voucher",voucher],["request_id",randomUUID()]].map(([k,v])=><input key={k} name={k} type="hidden" value={v}/>)}<label>Pembayaran<select name="payment"><option value="cod">COD</option><option value="manual_transfer">Transfer manual</option></select></label><label>Catatan<textarea name="notes" maxLength="500"/></label><Submit pendingLabel="Memproses pesanan…">Buat pesanan uji</Submit></form><small>Total dapat berubah saat stok/promosi berubah. Jangan lakukan pembayaran riil di staging.</small></div>}</article></div></>;}
async function Orders({user,search}){const data=rows(await api(query("orders",{select:"id,order_number,status,payment_status,payment_method,total_amount,created_at,order_items(product_name,quantity,unit_price),manual_payment_proofs(id,status)",user_id:"eq."+user.id,order:"created_at.desc",limit:"100"})));return <><Head tag="AKUN" title="Pesanan saya" desc="Riwayat transaksi dari backend terintegrasi."/>{search.created&&<p className="notice">Pesanan berhasil dibuat.</p>}{search.proof&&<p className="notice">Bukti dikirim untuk diperiksa.</p>}<Table data={data} columns={[["order_number","Nomor pesanan"],["created_at","Tanggal",date],["status","Status"],["payment_status","Pembayaran"],["total_amount","Total",money],["order_items","Item",v=>rows(v).map(i=>i.product_name+" × "+i.quantity).join(", ")],["manual_payment_proofs","Bukti transfer",v=>rows(v).length?<div className="form compact">{rows(v).map(p=><a key={p.id} className="textlink" href={"/api/payment-proofs/"+p.id} target="_blank" rel="noopener noreferrer">Lihat bukti ({p.status})</a>)}</div>:"—"]]} action={x=>x.payment_method==="manual_transfer"&&x.payment_status==="pending"&&x.status==="pending_payment"&&!rows(x.manual_payment_proofs).some(p=>p.status==="pending")?<details><summary>Unggah bukti</summary><form action={actions.uploadProof} className="form compact"><input type="hidden" name="order" value={x.id}/><label>Bukti (maks. 3 MB)<input type="file" name="file" accept="image/jpeg,image/png,image/webp,application/pdf" required/></label><label>Nominal transfer<input name="amount" type="number" min=".01" step=".01" required defaultValue={x.total_amount}/></label><label>Bank<input name="bank" maxLength="120"/></label><label>Nama pengirim<input name="payer" maxLength="120"/></label><Submit pendingLabel="Mengunggah…">Kirim bukti</Submit></form></details>:null}/></>;}
async function Admin({role,section,search,operational}){const superAdmin=role.superAdmin;const stores=role.members.map(m=>m.store_id);if(!superAdmin&&!stores.length)return <Empty text="Akses admin ditolak."/>;const onlySuper=["cms","users","audit","returns","stores"];if(onlySuper.includes(section)&&!superAdmin)return <Empty text="Hanya Super Admin."/>;const scope=stores.length?"in.("+stores.join(",")+")":"eq.00000000-0000-0000-0000-000000000000";const scoped=(table,params)=>api(query(table,{...params,...(!superAdmin?{store_id:scope}:{})}));let body;
if(section==="finance"){body=await FinanceWorkspace({role,search});}
else if(section==="pos"){body=await PosWorkspace({role,search});}
else if(section==="stores"&&operational){body=await StoresWorkspace({search,commerce:storefrontEnabled()});}
 else if(section==="returns"&&operational){body=await ReturnsWorkspace({search});}
 else if(section==="cms"&&operational&&search.preview==="1"){body=<><p className="notice">Pratinjau draf. <Link href="/admin/cms" className="textlink">Kembali ke editor</Link></p>{await Landing({role})}</>;}
 else if(section==="cms"){const [content,publication,media]=await Promise.all([getLanding(),rpc("kkmp_cms_admin_v1"),rpc("kkmp_cms_media_list_v1")]);const revisions=rows(publication.revisions);body=<><Head tag="CMS" title="Kelola website koperasi" desc="Simpan draf, pilih revisi yang sudah diperiksa, lalu publikasikan secara eksplisit."/><p className="notice">{publication.published?"Revisi diterbitkan: "+date(publication.published.published_at):"Belum ada konten diterbitkan."} · Situs publik {publicSiteEnabled()?"diaktifkan":"masih dikunci"}</p>{(search.saved||search.published||search.unpublished)&&<p role="status" className="notice">Perubahan disimpan.</p>}<section className="panel section"><h2>Pustaka foto</h2><p>Unggah JPG, PNG atau WebP, maksimal 256 KiB per foto. Simpan draf sebelum mengunggah foto baru.</p><form action={actions.addCmsMedia} className="form"><label>Foto<input type="file" name="file" accept="image/jpeg,image/png,image/webp" required/></label><label>Teks alternatif<input name="alt" required maxLength="200"/></label><Submit>Unggah foto</Submit></form>{search.media&&<p className="notice">Foto tersedia untuk dipilih di draf.</p>}<div className="cms-library">{rows(media).map(x=><figure key={x.id}><img className="cms-thumb" src={"/api/cms-media/"+x.id} alt={x.alt}/><figcaption>{x.alt}</figcaption></figure>)}</div></section><form action={actions.saveLanding} className="form panel">{Object.keys(defaults).map(k=><label key={k}>{({eyebrow:"Identitas",title:"Judul utama",description:"Deskripsi utama",about:"Tentang koperasi",vision:"Visi",contact:"Kontak",mission:"Misi",services:"Layanan",hours:"Jam layanan"})[k]}<textarea required name={k} defaultValue={content[k]} maxLength="2000"/></label>)}<ContentEditor content={content} media={rows(media)}/><Submit>Simpan draf baru</Submit><Link className="secondary" href={operational?"/admin/cms?preview=1":"/"}>Lihat draf</Link></form><section className="panel section"><h2>Riwayat revisi</h2><p>Pilih revisi yang akan tampil di website koperasi.</p><Table data={revisions} columns={[[ "created_at","Tanggal",date],["title","Judul"]]} action={x=>publication.published?.revision_id===x.id?<strong>Terbit</strong>:<form action={actions.publishLanding}><input type="hidden" name="revision" value={x.id}/><Submit>Publikasikan revisi</Submit></form>}/>{publication.published&&<form action={actions.unpublishLanding}><Submit>Tarik publikasi</Submit></form>}</section></>;}
else if(section==="orders"&&operational){body=await AdminOrders({scoped,search});}
 else if(section==="orders"){const data=rows(superAdmin?await rpc("superadmin_list_orders",{}):await scoped("orders",{select:"id,store_id,order_number,status,payment_status,total_amount,created_at",order:"created_at.desc",limit:"100"}));body=<><Head tag="BACK-OFFICE" title="Pengelolaan pesanan"/><Table data={data} columns={[["order_number","Pesanan"],["status","Status"],["payment_status","Pembayaran"],["total_amount","Total",money],["created_at","Tanggal",date]]} action={x=><form action={actions.setOrder} className="form compact"><input type="hidden" name="store" value={x.store_id}/><input type="hidden" name="order" value={x.id}/><select aria-label="Status pesanan" name="status" defaultValue={orderStatuses.includes(x.status)?x.status:""}><option value="" disabled>Pilih status</option>{orderStatuses.map(s=><option key={s}>{s}</option>)}</select><input name="note" placeholder="Catatan"/><Submit>Ubah status</Submit></form>}/></>;}
else if(section==="products"){body=await ProductsWorkspace({role,search});}
else if(section==="payments"){const orders=rows(await scoped("orders",{select:"id,store_id,order_number,total_amount,payment_status,manual_payment_proofs(id,amount,status,bank_name,payer_name,created_at)",order:"created_at.desc",limit:"100"}));const data=orders.flatMap(o=>rows(o.manual_payment_proofs).map(p=>({...p,store_id:o.store_id,order_number:o.order_number,order_total:o.total_amount,order_payment_status:o.payment_status}))).sort((a,b)=>Number(b.status==="pending")-Number(a.status==="pending")||String(b.created_at).localeCompare(String(a.created_at)));body=<><Head tag="BACK-OFFICE" title="Pembayaran" desc="Periksa berkas asli dan mutasi rekening sebelum menyetujui. Tidak ada verifikasi bank otomatis."/>{search.saved&&<p className="notice">Keputusan disimpan.</p>}<Table data={data} columns={[["order_number","Pesanan"],["bank_name","Bank"],["amount","Nominal bukti",money],["order_total","Tagihan",money],["status","Status"],["created_at","Diterima",date]]} action={x=><><a className="secondary" href={"/api/payment-proofs/"+x.id} target="_blank" rel="noopener noreferrer">Lihat bukti</a>{x.status==="pending"&&<details><summary>Verifikasi</summary><form action={actions.verifyPayment} className="form compact"><input type="hidden" name="store" value={x.store_id}/><input type="hidden" name="proof" value={x.id}/><label>Keputusan<select name="decision"><option value="reject">Tolak</option>{x.order_payment_status==="pending"&&x.amount!=null&&Number(x.amount)===Number(x.order_total)&&<option value="approve">Setujui</option>}</select></label><label>Catatan pemeriksaan<input name="note" required maxLength="500"/></label><label className="check"><input type="checkbox" name="confirmed"/>Bukti asli dan mutasi rekening telah diperiksa (wajib jika setuju)</label><Submit>Simpan keputusan</Submit></form></details>}</>}/></>;}
else if(section==="operations"){body=await OperationsWorkspace({role,search,operational});}
else if(section==="users"){const [users,shops]=await Promise.all([rpc("superadmin_list_users",{}),rpc("superadmin_list_stores")]);const data=rows(users);const self=await session();body=<><Head tag="RBAC" title="Pengguna & peran" desc="Hak akses berasal dari Supabase Auth dan keanggotaan toko, bukan dari metadata yang dapat diubah pengguna."/><Table data={data} columns={[["email","Email"],["full_name","Nama"],["is_super_admin","Super Admin"],["memberships","Keanggotaan",v=>rows(v).map(m=>m.role).join(", ")||"—"]]} action={x=>x.user_id===self.id?<small>Akun sendiri dilindungi</small>:<><form action={actions.setMembership} className="form compact"><input type="hidden" name="user" value={x.user_id}/><label>Toko<select name="store" required>{rows(shops).map(s=><option key={s.id} value={s.id}>{s.name}</option>)}</select></label><label>Peran<select name="role"><option>staff</option><option>admin</option><option>owner</option></select></label><label>Tindakan<select name="enabled"><option value="yes">Aktifkan</option><option value="no">Hapus akses</option></select></label><button>Ubah keanggotaan</button></form><form action={actions.setPlatformRole} className="form compact"><input type="hidden" name="user" value={x.user_id}/><label>Super Admin<select name="enabled" defaultValue={x.is_super_admin?"yes":"no"}><option value="no">Tidak</option><option value="yes">Ya</option></select></label><button>Simpan peran pusat</button></form></>}/></>;}
else if(section==="audit"){const data=rows(await rpc("superadmin_audit_logs",{p_limit:100}));body=<><Head tag="RBAC & AUDIT" title="Log aktivitas"/><Table data={data} columns={[["created_at","Tanggal",date],["actor_email","Aktor"],["action","Aksi"],["entity_type","Entitas"],["store_name","Toko"]]}/></>;}
else if(!section){const data=superAdmin?await rpc("superadmin_dashboard"):null;const orders=rows(await scoped("orders",{select:"id,status,total_amount",order:"created_at.desc",limit:"100"}));body=<><Head tag="KKMP KERTEN" title="Ringkasan admin" desc="Aktivitas toko sesuai hak akses Anda."/><div className="grid three">{[["Pesanan terbaru",orders.length],["Dalam proses",orders.filter(o=>["confirmed","processing","ready_to_ship"].includes(o.status)).length],["Nilai pesanan terbaru",money(orders.reduce((a,b)=>a+Number(b.total_amount||0),0))]].map(([l,v])=><article key={l}><span className="eyebrow">{l}</span><h2>{v}</h2><small>Hingga 100 pesanan terbaru</small></article>)}</div>{data&&<article className="section"><h2>Ringkasan koperasi</h2><dl className="metrics">{Object.entries(data).filter(([k,v])=>typeof v==="number").map(([k,v])=><div key={k}><dt>{k.replaceAll("_"," ")}</dt><dd>{v}</dd></div>)}</dl></article>}</>;}
else notFound();return <div className="adminlayout"><AdminNav superAdmin={superAdmin} section={section} operational={operational}/><section className="adminmain">{body}</section></div>;}
export default async function Page({params,searchParams}) {
 const {slug=[]}=await params;
 const search=await searchParams;
 const path=slug.join("/");
 if(storefrontEnabled()&&slug[0]!=="admin"){
  const validProduct=slug[0]==="marketplace"&&slug.length===2&&uuid.test(slug[1]);
  const orderDetail=slug[0]==="orders"&&slug.length===2&&uuid.test(slug[1]);
  const newsPath=slug[0]==="berita"&&slug.length<=2;
  if(!["","login","register","marketplace","cart","checkout","orders"].includes(path)&&!validProduct&&!orderDetail&&!newsPath)notFound();
  const user=await session();
  const next=shopReturn(search.next);
  if((path==="checkout"||path==="orders"||orderDetail)&&!user)redirect("/login?"+new URLSearchParams({next:"/"+path}));
  if((path==="login"||path==="register")&&user)redirect(next);
  let content;
  try{
   if(path==="login"||path==="register")content=<ShopLogin next={next} error={search.error} register={path==="register"}/>;
   else if(path==="marketplace")content=await ShopCatalog({search});
   else if(validProduct)content=await ShopProduct({productId:slug[1],search});
   else if(path==="cart")content=await ShopCart({user,search});
   else if(path==="checkout")content=await ShopCheckout({user,search});
   else if(path==="orders")content=await ShopOrders({user,search});
   else if(orderDetail)content=await ShopOrder({user,orderId:slug[1],search});
   else {
    const published=await getPublicLanding();
    if(published){
     if(newsPath)content=slug[1]&&!published.news.some(n=>n.slug===slug[1])?<Empty text="Berita tidak ditemukan."/>:<News content={published} slug={slug[1]}/>;
     else{
      const products=rows(await publicRpc("kkmp_web_catalog_v1").catch(()=>[])).slice(0,4);
      content=<><LandingView content={published} role={{superAdmin:false}} products={products}/>
      {seoEnabled()&&<StructuredData data={{"@context":"https://schema.org","@type":"Organization",name:"Koperasi Kelurahan Merah Putih Kerten",url:siteOrigin(),logo:siteOrigin()+"/branding/kkmp-kerten.png"}}/>}</>;
     }
    }else content=<Empty text="Informasi koperasi sedang tidak tersedia."/>;
   }
  }catch(error){content=<ShopAlert message={error.message||"Layanan sedang tidak tersedia."}/>;}
  return <ShopShell path={path} user={user}>{content}</ShopShell>;
 }
 const catalogOnly=publicCatalogOnly();
 const operational=operationalAdmin();
 const publicPath=!path||["berita","marketplace"].includes(slug[0])&&slug.length<=2;
 const adminPath=slug[0]==="admin"&&slug.length<=2;
 const knownSections=["pos","finance","orders","products","payments","operations","cms","users","audit",...(operational?["returns","stores"]:[])];
 if(adminPath&&slug[1]&&!knownSections.includes(slug[1]))notFound();
 if(catalogOnly&&!publicPath&&!(operational&&(adminPath||path==="login")))notFound();

 // Public pages use the published revision even when an editor is signed in.
 const user=catalogOnly&&publicPath?null:await session();
 if(path==="login"&&operational&&user)redirect("/admin");
 if(!user&&adminPath&&adminLoginEnabled())redirect(storefrontEnabled()?"/login?"+new URLSearchParams({next:"/"+path}):"/login");
 if(!user&&publicPath&&publicSiteEnabled()){
  const publicShell=children=><PublicShell path={path} showAccount={adminLoginEnabled()} account={operational?{href:"/admin",label:"Admin koperasi"}:undefined}>{children}</PublicShell>;
  try{
   const published=await getPublicLanding();
   if(published){
    if(!path){
     const products=rows(await publicRpc("kkmp_web_catalog_v1").catch(()=>[])).slice(0,4);
     return publicShell(<>
      <LandingView content={published} role={{superAdmin:false}} products={products} catalogOnly={catalogOnly}/>
      {seoEnabled()&&<StructuredData data={{"@context":"https://schema.org","@type":"Organization",name:"Koperasi Kelurahan Merah Putih Kerten",url:siteOrigin(),logo:siteOrigin()+"/branding/kkmp-kerten.png"}}/>}
     </>);
    }
    if(slug[0]==="berita"){
     if(slug[1]&&!published.news.some(n=>n.slug===slug[1]))return publicShell(<Empty text="Berita tidak ditemukan."/>);
     return publicShell(<News content={published} slug={slug[1]}/>);
    }
    if(path==="marketplace")return publicShell(await Market({search,guest:true}));
    return publicShell(await ProductDetail({productId:slug[1],guest:true}));
   }
  }catch{}
  if(catalogOnly)return publicShell(<ErrorBox message="Layanan katalog sedang tidak tersedia. Silakan coba lagi."/>);
 }
 if(!user)return <Login error={search.error} operational={operational}/>;

 let role;
 try{role=await roles();}
 catch{
  return <main className="container"><ErrorBox message="Layanan hak akses sedang tidak tersedia."/><form action={actions.logout}><button>Keluar</button></form></main>;
 }
 let content;
 try{
  if(adminPath)content=await Admin({role,section:slug[1],search,operational});
  else if(!path||path==="login")content=await Landing({role});
  else if(slug[0]==="berita"&&slug.length<=2)content=<News content={await getLanding()} slug={slug[1]}/>;
  else if(path==="marketplace")content=await Market({search});
  else if(slug[0]==="marketplace"&&slug.length===2)content=await ProductDetail({productId:slug[1]});
  else if(path==="cart")content=await Cart({user,search});
  else if(path==="orders")content=await Orders({user,search});
  else content=<Empty text="Halaman tidak ditemukan."/>;
 }catch(error){content=<ErrorBox message={error.message||"Layanan belum tersedia."}/>;}
 return <Shell user={user} role={role} path={path} operational={operational}><ErrorBox message={search.error}/>{content}</Shell>;
}
