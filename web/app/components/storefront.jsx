import Link from "next/link";
import {randomUUID} from "node:crypto";
import {Brand,GraphicIcon} from "./interface.jsx";
import {ProductPhoto} from "./product-photo.jsx";
import {ProductGallery} from "./product-gallery.jsx";
import {Submit} from "./submit.jsx";
import {BuyControls,CheckoutForms,RegisterForm} from "./shop-forms.jsx";
import {catalogFilters} from "../../lib/contracts.mjs";
import {rpc,publicCategories} from "../../lib/server.js";
import {cartCount,shoppingCart,storefrontProducts,shopOptions,customerAddresses,customerOrders,customerOrder} from "../../lib/storefront.js";
import {asRows,buyOptions,orderDate,orderLabels,shopMoney} from "../../lib/storefront.mjs";
import {login,logout} from "../actions.js";
import {shopAddress,shopCancelOrder,shopChangeItem,shopMergeCart,shopPayment} from "../shop-actions.js";

const paymentLabels={pending:"Menunggu pembayaran",paid:"Dibayar",cancelled:"Dibatalkan",expired:"Kedaluwarsa",refunded:"Dikembalikan",failed:"Gagal"};
const listingTitle="Belanja kebutuhan harian";

export function ShopAlert({message}){
 return typeof message==="string"&&message?<p className="shop-alert" role="alert">{message.slice(0,240)}</p>:null;
}

export async function ShopShell({children,path,user}){
 const count=await cartCount(user).catch(()=>0);
 const active=key=>path===key||path.startsWith(key+"/")?"page":undefined;
 return <div className="shop-site">
  <a className="skip" href="#main">Lewati navigasi</a>
  <header className="shop-header">
   <div className="shop-header-inner">
    <Brand/>
    <nav aria-label="Navigasi utama" className="shop-main-nav">
     <Link href="/" aria-current={!path?"page":undefined}>Beranda</Link>
     <Link href="/marketplace" aria-current={active("marketplace")}>Belanja</Link>
     <Link href="/berita" aria-current={active("berita")}>Berita</Link>
    </nav>
    <nav aria-label="Akun dan keranjang" className="shop-header-tools">
     <Link href="/cart" className="shop-cart-link" aria-current={active("cart")} aria-label={count?"Keranjang, "+count+" barang":"Keranjang"}>
      <GraphicIcon name="shopping-cart"/><span className="shop-cart-label">Keranjang</span>{count>0&&<b>{count}</b>}
     </Link>
     {user?<details className="shop-account"><summary>Akun</summary><div className="shop-account-menu">
      <Link href="/orders">Pesanan saya</Link><Link href="/admin">Admin koperasi</Link>
      <form action={logout}><button type="submit" className="quiet">Keluar</button></form>
     </div></details>:<Link className="shop-button shop-header-login" href="/login">Masuk</Link>}
    </nav>
   </div>
  </header>
  <main className="shop-container" id="main">{children}</main>
  <footer className="shop-footer"><div className="shop-footer-inner">
   <div><Brand/><p>Kerten, Laweyan, Surakarta</p></div>
   <nav aria-label="Layanan koperasi"><Link href="/marketplace">Belanja</Link><Link href="/orders">Pesanan saya</Link><Link href="/admin">Admin koperasi</Link></nav>
   <nav aria-label="Tentang koperasi"><Link href="/#tentang">Profil koperasi</Link><Link href="/berita">Berita</Link><Link href="/#kontak">Kontak</Link></nav>
  </div></footer>
 </div>;
}

export function ShopLogin({next,error,register=false}){
 const staff=next==="/admin"||next.startsWith("/admin/");
 return <div className="shop-auth">
  <div className="shop-auth-intro">
   <div className="shop-auth-logo"><img src="/branding/kkmp-kerten.png" alt="" width="100" height="100"/></div>
   <h1>{staff?"Admin KKMP Kerten":register?"Buat akun koperasi":"Masuk ke KKMP Kerten"}</h1>
   <p>{staff?"Gunakan akun pengelola untuk mengakses administrasi koperasi.":"Gunakan akun yang sama untuk belanja di website dan aplikasi Android."}</p>
   <Link href="/marketplace" className="shop-text-link">Lihat katalog →</Link>
  </div>
  <section className="shop-card shop-auth-form">
   <h2>{register?"Daftar":"Masuk"}</h2>
   <ShopAlert message={error}/>
   {register?<RegisterForm next={next}/>:<form action={login} className="shop-form">
    <input type="hidden" name="next" value={next}/>
    <label>Email<input name="email" type="email" autoComplete="username" required maxLength={254}/></label>
    <label>Kata sandi<input name="password" type="password" autoComplete="current-password" required maxLength={4096}/></label>
    <Submit pendingLabel="Memeriksa akun…">{staff?"Masuk ke admin":"Masuk"}</Submit>
   </form>}
   {!staff&&<p className="shop-auth-switch">{register?"Sudah punya akun?":"Belum punya akun?"}{" "}
    <Link href={(register?"/login":"/register")+"?"+new URLSearchParams({next})}>{register?"Masuk":"Daftar"}</Link>
   </p>}
  </section>
 </div>;
}

function ProductCard({product}){
 const variants=buyOptions(product);
 const inStock=variants.some(item=>item.stock>0);
 const prices=(inStock?variants.filter(item=>item.stock>0):variants).map(item=>item.price);
 const price=Math.min(...prices);
 return <article className="shop-product-card">
  <Link href={"/marketplace/"+product.id} aria-label={"Lihat "+product.name}>
   <div className="shop-card-photo"><ProductPhoto product={product}/></div>
   <div className="shop-product-card-text">
    {product.category_name&&<span>{product.category_name}</span>}<h3>{product.name}</h3>
    <div><strong>{new Set(prices).size>1?"Mulai ":""}{shopMoney(price)}</strong><small> / {product.unit||"pcs"}</small></div>
    <span className={inStock?"shop-product-available":"shop-product-unavailable"}>{inStock?"Tersedia":"Stok habis"}</span>
   </div>
  </Link>
 </article>;
}

export async function ShopCatalog({search}){
 const {term,cat,page}=catalogFilters(search);
 const [result,categories]=await Promise.all([storefrontProducts({p_query:term,p_category:cat||null,p_page:page}),publicCategories()]);
 const products=asRows(result);
 const href=p=>{
  const params=new URLSearchParams();
  if(term)params.set("q",term);
  if(cat)params.set("category",cat);
  if(p>1)params.set("page",p);
  return "/marketplace"+(params.size?"?"+params:"");
 };
 return <>
  <section className="shop-catalog-intro"><div><p>KKMP Kerten</p><h1>{listingTitle}</h1>
   <span>Pilih produk koperasi, pesan dari web, dan ambil di toko.</span></div>
   <span className="shop-catalog-icon" aria-hidden="true"><GraphicIcon name="shopping-cart"/></span>
  </section>
  <ShopAlert message={search.error}/>
  <form action="/marketplace" className="shop-search">
   <label>Cari produk<input type="search" name="q" defaultValue={term} placeholder="Misalnya gula pasir" maxLength={100}/></label>
   <label>Kategori<select name="category" defaultValue={cat}>
    <option value="">Semua kategori</option>{asRows(categories).map(item=><option value={item.id} key={item.id}>{item.name}</option>)}
   </select></label>
   <button className="shop-button">Cari</button>
  </form>
  <div className="shop-section-heading"><h2>{term?"Hasil pencarian":"Produk koperasi"}</h2>{term&&<span>“{term}”</span>}</div>
  {products.length?<div className="shop-product-grid">{products.slice(0,24).map(product=><ProductCard key={product.id} product={product}/>)}</div>
   :<div className="shop-empty"><h2>Produk tidak ditemukan</h2><Link className="shop-secondary" href="/marketplace">Lihat semua produk</Link></div>}
  {(page>1||products.length>24)&&<nav className="shop-pagination" aria-label="Halaman katalog">
   {page>1&&<Link href={href(page-1)} className="shop-secondary">Sebelumnya</Link>}
   <span>Halaman {page}</span>
   {products.length>24&&page<1000&&<Link href={href(page+1)} className="shop-secondary">Berikutnya</Link>}
  </nav>}
 </>;
}

export async function ShopProduct({productId,search}){
 const product=asRows(await storefrontProducts({p_product:productId}))[0];
 if(!product)return <div className="shop-empty"><h1>Produk tidak tersedia</h1><Link className="shop-secondary" href="/marketplace">Kembali ke belanja</Link></div>;
 const [options,result]=await Promise.all([shopOptions(product.store_id),storefrontProducts({p_category:product.category_id??null})]);
 const similar=asRows(result).filter(item=>item.id!==product.id).slice(0,3);
 const req=randomUUID();
 const description=[product.short_description,product.description].map(value=>String(value??"").trim()).filter(value=>value&&value.toLowerCase()!=="tes produk");
 return <>
  <nav className="shop-breadcrumb" aria-label="Lokasi halaman"><Link href="/marketplace">Belanja</Link><span aria-hidden="true">/</span><span aria-current="page">{product.name}</span></nav>
  <ShopAlert message={search.error}/>
  <section className="shop-product-detail">
   <div className="shop-detail-visual"><ProductGallery product={product}/></div>
   <div className="shop-detail-content">
    <p className="shop-product-store">{product.category_name||product.store_name}</p>
    <h1>{product.name}</h1>
    {description[0]&&<p className="shop-product-description">{description[0]}</p>}
    <BuyControls key={req} product={product} requestId={req} options={options}/>
   </div>
  </section>
  {description.length>1&&description[1]!==description[0]&&<section className="shop-card shop-product-about"><h2>Detail produk</h2><p>{description[1]}</p></section>}
  {similar.length>0&&<section className="shop-related"><div className="shop-section-heading"><h2>Produk lain</h2><Link href="/marketplace">Lihat semua →</Link></div>
   <div className="shop-product-grid">{similar.map(item=><ProductCard key={item.id} product={item}/>)}</div>
  </section>}
 </>;
}

function CartLine({line,guest}){
 const {product,option}=line;
 return <article className="shop-cart-line">
  <div className="shop-line-photo">{product&&<ProductPhoto product={product}/>}</div>
  <div className="shop-line-body">
   {product?<Link href={"/marketplace/"+product.id}>{product.name}</Link>:<strong>Produk sudah tidak tersedia</strong>}
   {option?.name&&<small>{option.name}</small>}
   <small>{option?shopMoney(option.price)+" / "+(product?.unit||"pcs"):"Hapus barang ini dari keranjang."}</small>
   {!line.valid&&product&&<span className="shop-line-alert">Stok atau varian berubah. Perbarui jumlah atau hapus.</span>}
   <form action={shopChangeItem} className="shop-line-controls">
    <input type="hidden" name="guest" value={guest?"1":"0"}/>
    <input type="hidden" name="item" value={line.id??""}/>
    <input type="hidden" name="product" value={line.product_id}/>
    <input type="hidden" name="variant" value={line.variant_id??""}/>
    {option?.stock>0&&<><label className="shop-sr" htmlFor={(guest?"guest-":"account-")+line.key}>Jumlah {product?.name}</label>
     <input id={(guest?"guest-":"account-")+line.key} name="quantity" type="number" min="1" max={option.stock}
      defaultValue={Math.min(line.quantity,option.stock)} required/><button className="shop-text-link" type="submit">Perbarui</button></>}
    <button className="shop-text-link" type="submit" name="intent" value="remove" formNoValidate>Hapus</button>
   </form>
  </div>
  <strong className="shop-line-total">{line.valid?shopMoney(option.price*line.quantity):"—"}</strong>
 </article>;
}

export async function ShopCart({user,search}){
 const cart=await shoppingCart(user);
 const count=cart.lines.reduce((sum,line)=>sum+line.quantity,0);
 return <>
  <header className="shop-page-heading"><h1>Keranjang</h1><Link href="/marketplace" className="shop-text-link">Lanjut belanja →</Link></header>
  <ShopAlert message={search.error}/>
  {search.added&&<p className="shop-success" role="status">Barang ditambahkan ke keranjang.</p>}
  {!cart.lines.length&&!cart.pending.length?<div className="shop-empty"><GraphicIcon name="shopping-cart"/><h2>Keranjang masih kosong</h2>
   <Link className="shop-button" href="/marketplace">Mulai belanja</Link></div>:<div className="shop-checkout-grid">
   <div>
    {cart.pending.length>0&&<section className="shop-card shop-pending-cart"><h2>Barang dari perangkat ini</h2>
     <p>Periksa jumlah yang tersedia, lalu gabungkan dengan keranjang akun Anda.</p>
     {cart.pending.map(line=><CartLine key={line.key} line={line} guest/>)}
     <form action={shopMergeCart}><Submit pendingLabel="Menggabungkan…">Gabungkan keranjang</Submit></form>
    </section>}
    {cart.lines.length>0&&<section className="shop-card shop-cart-list" aria-label="Barang di keranjang">
     {cart.lines.map(line=><CartLine key={line.key} line={line} guest={!user}/>)}
    </section>}
   </div>
   <section className="shop-card shop-order-summary"><h2>Ringkasan belanja</h2>
    <dl className="shop-totals"><div><dt>Subtotal · {count} barang</dt><dd>{shopMoney(cart.subtotal)}</dd></div></dl>
    <p className="shop-muted">Ongkir dan voucher dihitung saat meninjau pesanan.</p>
    {cart.canCheckout?<Link className="shop-button" href={user?"/checkout":"/login?next=%2Fcheckout"}>{user?"Lanjut checkout":"Masuk untuk checkout"}</Link>
     :<p className="shop-muted">Periksa barang dan stok sebelum checkout.</p>}
   </section>
  </div>}
 </>;
}

function AddressForm(){
 return <details className="shop-card shop-address-form" id="tambah-alamat"><summary>Tambah alamat pengantaran</summary>
  <form action={shopAddress} className="shop-form">
   <div className="shop-field-grid">
    <label>Label alamat<input name="label" placeholder="Rumah" maxLength={80}/></label>
    <label>Nama penerima<input name="name" autoComplete="name" required maxLength={120}/></label>
    <label>Nomor telepon<input type="tel" name="phone" autoComplete="tel" maxLength={24} required/></label>
    <label>Kode pos<input name="postal" autoComplete="postal-code" inputMode="numeric" maxLength={10}/></label>
    <label>Provinsi<input name="province" autoComplete="address-level1" required maxLength={100}/></label>
    <label>Kota / kabupaten<input name="city" autoComplete="address-level2" required maxLength={100}/></label>
    <label>Kecamatan<input name="district" autoComplete="address-level3" required maxLength={100}/></label>
   </div>
   <label>Alamat lengkap<textarea name="address" autoComplete="street-address" rows={2} required maxLength={500}/></label>
   <Submit>Simpan alamat</Submit>
  </form>
 </details>;
}

export async function ShopCheckout({user,search}){
 const cart=await shoppingCart(user);
 if(!cart.canCheckout)return <div className="shop-empty"><h1>Periksa keranjang Anda</h1><p>Stok dan jumlah barang harus sesuai sebelum melanjutkan.</p>
  <Link className="shop-button" href="/cart">Kembali ke keranjang</Link></div>;
 const options=await shopOptions(cart.storeId);
 if(!options)return <div className="shop-empty"><h1>Toko sedang tutup</h1><Link className="shop-secondary" href="/cart">Kembali ke keranjang</Link></div>;
 const addresses=options.delivery_areas?.length?await customerAddresses(user):[];
 return <>
  <header className="shop-page-heading"><h1>Checkout</h1><Link className="shop-text-link" href="/cart">Kembali ke keranjang</Link></header>
  <ShopAlert message={search.error}/>
  <CheckoutForms addresses={addresses} options={options} subtotal={cart.subtotal}
   defaultAddress={addresses.some(item=>item.id===search.address)?search.address:undefined}
   defaultShipping={search.shipping}/>
  {options.delivery_areas?.length>0&&<AddressForm/>}
 </>;
}

export async function ShopOrders({user,search}){
 const parsed=Number(search.page);
 const page=Number.isInteger(parsed)?Math.max(1,Math.min(parsed,1000)):1;
 const data=await customerOrders(user,page);
 return <>
  <header className="shop-page-heading"><h1>Pesanan saya</h1><Link href="/marketplace" className="shop-text-link">Lanjut belanja →</Link></header>
  {!data.length?<div className="shop-empty"><h2>Belum ada pesanan di halaman ini</h2><Link className="shop-button" href="/marketplace">Mulai belanja</Link></div>
   :<section className="shop-card shop-order-list">{data.slice(0,20).map(order=><article key={order.id}>
    <div><Link href={"/orders/"+order.id}>{order.order_number}</Link><small>{orderDate(order.created_at)} · {order.stores?.name}</small>
     <p>{asRows(order.order_items).slice(0,3).map(item=>item.quantity+" × "+item.product_name).join(", ")}</p></div>
    <div><span className="shop-status">{orderLabels[order.status]||order.status}</span><strong>{shopMoney(order.total_amount)}</strong></div>
   </article>)}</section>}
  {(page>1||data.length>20)&&<nav aria-label="Halaman pesanan" className="shop-pagination">
   {page>1&&<Link className="shop-secondary" href={"/orders?page="+(page-1)}>Sebelumnya</Link>}
   <span>Halaman {page}</span>
   {data.length>20&&page<1000&&<Link className="shop-secondary" href={"/orders?page="+(page+1)}>Berikutnya</Link>}
  </nav>}
 </>;
}

export async function ShopOrder({user,orderId,search}){
 const order=await customerOrder(user,orderId);
 if(!order)return <div className="shop-empty"><h1>Pesanan tidak ditemukan</h1><Link href="/orders" className="shop-secondary">Lihat pesanan saya</Link></div>;
 const pickup=order.shipping_method==="pickup";
 const awaiting=order.payment_method==="manual_transfer"&&order.payment_status==="pending"&&order.status==="pending_payment";
 const instructions=awaiting?await rpc("kkmp_web_payment_instructions_v1",{p_order_id:order.id}):null;
 const proofs=asRows(order.manual_payment_proofs);
 const payable=awaiting&&(!order.payment_due_at||Date.parse(order.payment_due_at)>Date.now());
 const address=order.address_snapshot??{};
 return <>
  <nav className="shop-breadcrumb" aria-label="Lokasi halaman"><Link href="/orders">Pesanan saya</Link><span aria-hidden="true">/</span><span>{order.order_number}</span></nav>
  <header className="shop-page-heading"><div><h1>{order.order_number}</h1><p>{orderDate(order.created_at)}</p></div>
   <span className="shop-status">{orderLabels[order.status]||order.status}</span></header>
  <ShopAlert message={search.error}/>
  {search.created&&<p className="shop-success" role="status">Pesanan berhasil dibuat dan masuk ke toko koperasi.</p>}
  {search.proof&&<p className="shop-success" role="status">Bukti pembayaran dikirim untuk diperiksa.</p>}
  <div className="shop-checkout-grid"><div>
   <section className="shop-card"><h2>Isi pesanan</h2>
    <ul className="shop-quote-lines">{asRows(order.order_items).map(item=><li key={item.id}>
     <span>{item.quantity} × {item.product_name}{item.variant_name&&" · "+item.variant_name}</span><strong>{shopMoney(item.subtotal)}</strong>
    </li>)}</ul>
   </section>
   {awaiting&&instructions&&<section className="shop-card shop-order-payment">
    <h2>Transfer bank</h2>
    <dl className="shop-totals"><div><dt>Bank</dt><dd>{instructions.bank_name}</dd></div><div><dt>Nomor rekening</dt><dd>{instructions.account_number}</dd></div>
     <div><dt>Atas nama</dt><dd>{instructions.account_name}</dd></div><div><dt>Jumlah transfer</dt><dd>{shopMoney(order.total_amount)}</dd></div></dl>
    {order.payment_due_at&&<p>Batas pembayaran {orderDate(order.payment_due_at)} WIB.</p>}
    {payable&&!proofs.some(proof=>proof.status==="pending")&&<form action={shopPayment} className="shop-form">
     <input type="hidden" name="order" value={order.id}/><label>Nama pengirim<input name="payer" required maxLength={120}/></label>
     <label>Bank pengirim<input name="bank" maxLength={120}/></label>
     <label>Bukti transfer<input type="file" name="file" accept="image/jpeg,image/png,image/webp,application/pdf" required/><small>Maksimal 3 MB</small></label>
     <Submit pendingLabel="Mengirim bukti…">Kirim bukti pembayaran</Submit>
    </form>}
   </section>}
   {proofs.length>0&&<section className="shop-card shop-order-payment"><h2>Bukti pembayaran</h2>
    <ul className="shop-quote-lines">{proofs.map(proof=><li key={proof.id}><span>{orderDate(proof.created_at)} · {({pending:"Diperiksa",approved:"Disetujui",rejected:"Ditolak"})[proof.status]||proof.status}
     {proof.status==="rejected"&&proof.admin_note&&<small>{proof.admin_note}</small>}</span>
     <a href={"/api/payment-proofs/"+proof.id} target="_blank" rel="noopener noreferrer">Lihat berkas</a></li>)}</ul>
   </section>}
  </div><div>
   <section className="shop-card shop-order-summary">
    <h2>Rincian pembayaran</h2><p>{order.payment_method==="manual_transfer"?"Transfer bank":pickup?"Bayar saat ambil":"Bayar saat menerima"}</p>
    <p className="shop-status">{paymentLabels[order.payment_status]||order.payment_status}</p>
    <dl className="shop-totals"><div><dt>Subtotal</dt><dd>{shopMoney(order.subtotal)}</dd></div><div><dt>Diskon</dt><dd>−{shopMoney(order.discount_amount)}</dd></div>
     <div><dt>Ongkir</dt><dd>{shopMoney(order.shipping_cost)}</dd></div><div className="shop-total"><dt>Total bayar</dt><dd>{shopMoney(order.total_amount)}</dd></div></dl>
    <h3>{pickup?"Ambil di toko":"Alamat pengantaran"}</h3>
    <p>{pickup?[order.stores?.name,order.stores?.address].filter(Boolean).join(" · "):[address.address_line,address.district,address.city].filter(Boolean).join(", ")}</p>
    {address.recipient_name&&<p>{address.recipient_name} · {address.phone}</p>}
    {pickup&&["confirmed","processing"].includes(order.status)&&<p className="shop-muted">Cek status pesanan sebelum berangkat ke toko.</p>}
    {order.payment_status!=="paid"&&["pending_payment","confirmed"].includes(order.status)&&<details className="shop-cancel">
     <summary>Batalkan pesanan</summary><form action={shopCancelOrder} className="shop-form"><input type="hidden" name="order" value={order.id}/>
      <label>Alasan pembatalan<input name="reason" required maxLength={300}/></label><Submit>Konfirmasi pembatalan</Submit>
     </form>
    </details>}
   </section>
   <section className="shop-card shop-order-payment"><h2>Riwayat status</h2>
    <ol className="shop-timeline">{asRows(order.order_status_history).toSorted((a,b)=>String(b.created_at).localeCompare(String(a.created_at))).map(item=><li key={item.id}>
     <strong>{orderLabels[item.status]||item.status}</strong><small>{orderDate(item.created_at)}</small></li>)}</ol>
   </section>
  </div></div>
 </>;
}
