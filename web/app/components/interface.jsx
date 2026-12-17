import Link from "next/link";
import {Navigation} from "./navigation.jsx";
import {ProductPhoto} from "./product-photo.jsx";
import {CmsPhoto,Organization,Gallery,News} from "./content-sections.jsx";
import * as actions from "../actions.js";
import {Submit} from "./submit.jsx";
export {Submit};
export function GraphicIcon({name}){return <img className="ui-icon" src={"/icons/"+name+".svg"} width="20" height="20" alt="" aria-hidden="true"/>;}
export function Brand(){return <Link href="/" className="brand"><img className="brandlogo" src="/branding/kkmp-kerten.png" alt="Logo KKMP Kerten" width="72" height="72"/><span>KKMP Kerten<small>Koperasi Kelurahan Merah Putih</small></span></Link>;}
export function Login({error, operational=false}) {
 return <div className="loginpage">
  <div className="flagline"/>
  <header className="loginheader"><Brand/><span className="muted">{operational?"Admin koperasi":"Portal internal"}</span></header>
  <main className="login">
   <section className="loginintro">
    <span className="eyebrow">KERTEN · SURAKARTA</span>
    <h1>{operational?"Admin KKMP Kerten":"Selamat datang di KKMP Kerten"}</h1>
    <p>{operational?"Kelola penjualan, stok, dan kegiatan koperasi dengan akun yang sama seperti di aplikasi Android.":"Kelola transaksi dan kegiatan koperasi melalui akun yang sama dengan aplikasi Android."}</p>
    {!operational&&<div className="logininfo"><strong>Akses pengujian terbatas</strong><p>Gunakan akun yang diizinkan untuk pengujian internal.</p></div>}
   </section>
   <section className="loginform">
    <h2>{operational?"Masuk ke admin":"Masuk akun"}</h2>
    <p>Gunakan email dan kata sandi akun koperasi.</p>
    {error&&<p role="alert" className="alert">Login gagal atau akun belum memiliki akses.</p>}
    <form action={actions.login} className="form">
     <label>Email<input name="email" type="email" autoComplete="username" required maxLength="254" placeholder="nama@email.com"/></label>
     <label>Kata sandi<input name="password" type="password" autoComplete="current-password" required maxLength="4096"/></label>
     <Submit pendingLabel="Memeriksa akun…">Masuk</Submit>
    </form>
    <small>{operational?"Akses untuk pengurus dan petugas toko.":"Hubungi pengurus jika mengalami kendala akses."}</small>
   </section>
  </main>
  <footer>KKMP Kerten <span>{operational?"Administrasi koperasi":"Lingkungan pengujian internal"}</span></footer>
 </div>;
}

export function Shell({user,role,children,path,operational=false}){
 const admin=role.superAdmin||role.members.length>0;
 const links=operational
  ? [["/admin","Admin"],["/","Website koperasi"],["/marketplace","Katalog"]]
  : [["/","Beranda"],["/marketplace","Marketplace"],["/cart","Keranjang"],["/orders","Pesanan"],...(admin?[["/admin","Ruang kerja"]]:[])];
 return <><a className="skip" href="#main">Lewati navigasi</a>
  <header className="siteheader"><Brand/><Navigation links={links} path={path}/><form action={actions.logout}><button className="quiet">Keluar</button></form></header>
  <div className="statusbar"><span>{operational?"Data operasional KKMP Kerten":"Lingkungan uji · tidak untuk transaksi nyata"}</span><span>{role.superAdmin?"Super Admin":admin?"Pengelola toko":"Pelanggan"} · {user.email}</span></div>
  <main id="main" className={"container "+(path.startsWith("admin")?"workspace":"")}>{children}</main>
  <SiteFooter account={operational?{href:"/admin",label:"Admin koperasi"}:undefined}/>
 </>;
}

export function AdminNav({superAdmin,section,operational=false}){
 const trade=[["orders","Pesanan","shopping-cart"],["products","Katalog & stok","package"],["payments","Pembayaran","report-money"],["operations","Pengadaan & gudang","package"]];
 if(superAdmin&&operational)trade.push(["returns","Retur & pengembalian","shopping-cart"]);
 const settings=[["cms","Konten website","layout-dashboard"],["users","Pengguna & peran","users"],["audit","Audit aktivitas","layout-dashboard"]];
 if(operational)settings.unshift(["stores","Toko","map-pin"]);
 const groups=[["Ruang kerja",[["","Ringkasan","layout-dashboard"],["pos","Kasir POS","cash-register"],["finance","Keuangan","report-money"]]],["Perdagangan",trade],...(superAdmin?[["Pengaturan",settings]]:[])];
 return <aside className="adminsidebar">
  <div className="sidebarheading">Ruang kerja KKMP</div>
  <nav className="adminnav" aria-label="Navigasi administrasi">
   {groups.map(([label,links])=><div className="navgroup" key={label}><span className="navgroup-title">{label}</span>
    {links.map(([p,n,ic])=><Link key={p} href={"/admin"+(p?"/"+p:"")} aria-current={(section||"")===p?"page":undefined}><GraphicIcon name={ic}/><span>{n}</span></Link>)}
   </div>)}
  </nav>
  <Link className="textlink" href="/">← Website koperasi</Link>
 </aside>;
}

export function LandingView({content,role,products=[],catalogOnly=false}){return <><section className="landinghero"><div className="landingcopy"><span className="eyebrow">{content.eyebrow}</span><h1>{content.title}</h1><p>{content.description}</p><div className="heroactions"><Link className="button" href="/marketplace">Lihat katalog produk</Link><a className="secondary" href="#tentang">Kenali koperasi <span aria-hidden="true">↗</span></a></div><div className="hero-location"><GraphicIcon name="map-pin"/> Kerten · Laweyan · Surakarta</div></div><div className="landingidentity">{content.heroImage?<CmsPhoto id={content.heroImage} alt="Foto utama koperasi"/>:<img src="/branding/kkmp-kerten.png" width="512" height="512" alt="Logo Koperasi Kelurahan Merah Putih Kerten"/>}<div><strong>Koperasi Merah Putih</strong><span>Kelurahan Kerten</span></div></div></section><nav className="quicklinks" aria-label="Jelajahi koperasi">{[["/#tentang","Profil","layout-dashboard"],["/#organisasi","Pengurus","users"],["/marketplace",catalogOnly?"Katalog":"Belanja","shopping-cart"],["/berita","Berita","layout-dashboard"],["/#galeri","Galeri","photo"]].map(([href,label,ic])=><Link key={href} href={href}><GraphicIcon name={ic}/><span>{label}</span><span aria-hidden="true" className="quick-arrow">↗</span></Link>)}</nav><section id="tentang" className="landingsection"><div><span className="eyebrow">Profil koperasi</span><h2>Mengenal KKMP Kerten</h2><p>{content.about}</p>{content.history&&<><h3>Sejarah</h3><p className="news-body">{content.history}</p></>}</div>{(content.vision||content.mission)&&<div className="vision">{content.vision&&<><h3>Visi</h3><p>{content.vision}</p></>}{content.mission&&<><h3>Misi</h3><p>{content.mission}</p></>}</div>}</section><Organization content={content}/><section id="layanan" className="landingsection serviceband"><div><GraphicIcon name="shopping-cart"/><h2>Layanan koperasi</h2><p>{content.services}</p></div><Link className="button" href="/marketplace">Buka marketplace</Link></section>{products.length>0&&<section className="section"><div className="pagehead"><span className="eyebrow">Katalog koperasi</span><h2>Produk pilihan koperasi</h2><Link className="textlink" href="/marketplace">Lihat semua produk →</Link></div><div className="grid products">{products.map(p=><article className="product" key={p.id}><Link href={"/marketplace/"+p.id}><CatalogPhoto product={p}/><div className="productbody"><h3>{p.name}</h3><strong className="price">{new Intl.NumberFormat("id-ID",{style:"currency",currency:"IDR",maximumFractionDigits:0}).format(Number(p.price))}</strong></div></Link></article>)}</div></section>}<News content={content}/><Gallery content={content}/><section id="kontak" className="landingsection"><div><GraphicIcon name="map-pin"/><h2>Hubungi koperasi</h2><p>{content.contact}</p><p>{content.hours}</p></div>{role.superAdmin&&<Link className="secondary" href="/admin/cms">Edit konten website</Link>}</section></>;}

export function PublicShell({children,path,showAccount=true,account={href:"/login",label:"Masuk akun"}}){return <><a className="skip" href="#main">Lewati navigasi</a><header className="siteheader"><Brand/><Navigation path={path} links={[["/","Beranda"],["/#tentang","Profil"],["/#organisasi","Pengurus"],["/marketplace","Marketplace"],["/berita","Berita"],["/#galeri","Galeri"]]}/>{showAccount&&<Link className="button" href={account.href}>{account.label}</Link>}</header><main id="main" className="container public-container">{children}</main><SiteFooter showAccount={showAccount} account={account}/></>;}
function SiteFooter({showAccount=true,account={href:"/login",label:"Masuk akun"}}){return <footer className="sitefooter"><div><Brand/><p>Kerten, Laweyan, Surakarta</p></div><div><strong>Jelajahi</strong><Link href="/#tentang">Profil koperasi</Link><Link href="/#organisasi">Struktur organisasi</Link><Link href="/berita">Berita</Link></div><div><strong>Layanan</strong><Link href="/marketplace">Marketplace</Link><Link href="/#kontak">Kontak</Link>{showAccount&&<Link href={account.href}>{account.label}</Link>}</div><div className="footerbottom">Koperasi Kelurahan Merah Putih Kerten</div></footer>;}
function CatalogPhoto({product}){return <ProductPhoto product={product}/>;}
