"use client";

import {useActionState,useState} from "react";
import {useFormStatus} from "react-dom";
import Link from "next/link";
import {buyOptions,shopMoney} from "../../lib/storefront.mjs";
import {shopAddItem,shopPlaceOrder,shopQuote,shopRegister} from "../shop-actions.js";
import {Submit} from "./submit.jsx";

function ActionButton({children,pending=false,disabled=false,name,value,secondary=false}){
 return <button className={secondary?"shop-secondary":"shop-button"} type="submit" name={name} value={value} disabled={disabled||pending} aria-busy={pending}>
  {pending?"Memproses…":children}
 </button>;
}

function BuyButtons({stock}){
 const {pending,data}=useFormStatus();
 const intent=data?.get("intent");
 return <div className="shop-buy-buttons">
  <button type="submit" name="intent" value="cart" className="shop-secondary" disabled={!stock||pending}>
   {pending&&intent==="cart"?"Menambahkan…":"Masukkan keranjang"}
  </button>
  <button type="submit" name="intent" value="buy" className="shop-button" disabled={!stock||pending}>
   {pending&&intent==="buy"?"Menyiapkan pesanan…":"Beli sekarang"}
  </button>
 </div>;
}

export function BuyControls({product,requestId,options}){
 const choices=buyOptions(product);
 const [variant,setVariant]=useState((choices.find(option=>option.stock>0)??choices[0]).id??"");
 const [qty,setQty]=useState(1);
 const selected=choices.find(option=>(option.id??"")===variant)??choices[0];
 const stock=selected.stock;
 const count=Math.min(Math.max(1,Number(qty)||1),stock||1);
 return <div className="shop-buy">
  <div className="shop-price-row"><strong className="shop-product-price">{shopMoney(selected.price)}</strong><span className="shop-unit">/ {product.unit||"pcs"}</span></div>
  <p className={stock?"shop-status shop-in-stock":"shop-status shop-sold-out"} aria-live="polite">{stock?"Stok tersedia":"Stok habis"}</p>
  <form action={shopAddItem} className="shop-form shop-buy-form">
   <input type="hidden" name="product" value={product.id}/>
   <input type="hidden" name="request" value={requestId}/>
   <input type="hidden" name="return_to" value={"/marketplace/"+product.id}/>
   {choices.some(option=>option.id)&&<label>Varian
    <select name="variant" value={variant} onChange={event=>{setVariant(event.target.value);setQty(1);}}>
     {choices.map(option=><option key={option.id} value={option.id}>{option.name} · {shopMoney(option.price)}{option.stock?"":" · Habis"}</option>)}
    </select>
   </label>}
   <div className="shop-quantity-row">
    <div><label htmlFor="purchase-quantity">Jumlah</label>
     <div className="shop-stepper">
      <button type="button" aria-label="Kurangi jumlah" disabled={count<=1||stock===0} onClick={()=>setQty(count-1)}>−</button>
      <input id="purchase-quantity" type="number" name="quantity" min="1" max={stock||1} value={qty}
       inputMode="numeric" required readOnly={!stock} onChange={event=>setQty(event.target.value)}
       onBlur={()=>setQty(count)}/>
      <button type="button" aria-label="Tambah jumlah" disabled={count>=stock} onClick={()=>setQty(count+1)}>+</button>
     </div>
    </div>
    <div className="shop-subtotal"><span>Subtotal</span><strong aria-live="polite">{shopMoney(selected.price*count)}</strong></div>
   </div>
   <BuyButtons stock={stock}/>
  </form>
  <div className="shop-fulfilment">
   <div><strong>Ambil di toko</strong><span>{options?.pickup_address||options?.store_name||product.store_name||"KKMP Kerten"}</span></div>
   {options?.delivery_areas?.length>0&&<div><strong>Pengantaran lokal</strong><span>Ongkir dihitung sesuai alamat saat checkout.</span></div>}
  </div>
 </div>;
}

export function RegisterForm({next}){
 const [state,action,pending]=useActionState(shopRegister,{});
 if(state.sent)return <div className="shop-success" role="status"><h2>Periksa email Anda</h2>
  <p>Ikuti tautan verifikasi yang dikirim ke {state.email}, lalu masuk dengan akun koperasi.</p>
  <Link className="shop-button" href={"/login?"+new URLSearchParams({next})}>Kembali ke halaman masuk</Link>
 </div>;
 return <form action={action} className="shop-form">
  {state.error&&<p className="shop-alert" role="alert">{state.error}</p>}
  <label>Nama lengkap<input name="name" autoComplete="name" required maxLength={120}/></label>
  <label>Email<input type="email" name="email" autoComplete="email" required maxLength={254}/></label>
  <label>Kata sandi<input type="password" name="password" autoComplete="new-password" minLength={8} maxLength={72} required/></label>
  <ActionButton pending={pending}>Buat akun</ActionButton>
 </form>;
}

function OrderPlacement({review}){
 const [state,action,pending]=useActionState(shopPlaceOrder,{});
 const {quote,shipping,request,address,voucher}=review;
 return <form action={action} className="shop-form shop-place-form">
  <input type="hidden" name="request" value={request}/>
  <input type="hidden" name="review" value={quote.review_key}/>
  <input type="hidden" name="shipping" value={shipping}/>
  <input type="hidden" name="address" value={address??""}/>
  <input type="hidden" name="voucher" value={voucher??""}/>
  {state.error&&<p className="shop-alert" role="alert">{state.error}</p>}
  {shipping==="pickup"&&<div className="shop-field-grid">
   <label>Nama pengambil<input name="name" autoComplete="name" required maxLength={120}/></label>
   <label>Nomor telepon<input type="tel" name="phone" autoComplete="tel" required maxLength={24}/></label>
  </div>}
  <fieldset className="shop-choices"><legend>Pembayaran</legend>
   <label className="shop-option"><input type="radio" name="payment" value="cod" defaultChecked/>
    <span><strong>{shipping==="pickup"?"Bayar saat ambil":"Bayar saat menerima"}</strong><small>{shipping==="pickup"?"Bayar langsung di toko.":"Bayar saat barang diserahkan."}</small></span>
   </label>
   {quote.options?.bank_transfer&&<label className="shop-option"><input type="radio" name="payment" value="manual_transfer"/>
    <span><strong>Transfer bank</strong><small>Nomor rekening dan unggahan bukti tersedia setelah pesanan dibuat.</small></span>
   </label>}
  </fieldset>
  <label>Catatan pesanan <small>(opsional)</small><textarea name="note" rows={2} maxLength={500}/></label>
  <ActionButton pending={pending}>Buat pesanan · {shopMoney(quote.total)}</ActionButton>
 </form>;
}

export function CheckoutForms({addresses,options,subtotal,defaultAddress,defaultShipping}){
 const [state,action,pending]=useActionState(shopQuote,{});
 const delivery=!!options.delivery_areas?.length;
 const [shipping,setShipping]=useState(delivery&&defaultShipping==="local_delivery"?"local_delivery":"pickup");
 const [address,setAddress]=useState(defaultAddress??addresses[0]?.id??"");
 const [voucher,setVoucher]=useState("");
 const [reviewVersion,setReviewVersion]=useState(0);
 const [submittedVersion,setSubmittedVersion]=useState(-1);
 const current=state.quote&&state.shipping===shipping&&state.address===(shipping==="pickup"?null:address)&&
  (state.voucher??"")===voucher.trim()&&submittedVersion===reviewVersion;
 const quote=current?state.quote:null;
 return <div className="shop-checkout-grid">
  <section className="shop-card"><h2>Penerimaan barang</h2>
   <form action={action} className="shop-form" onSubmit={()=>setSubmittedVersion(reviewVersion)}>
    <fieldset className="shop-choices"><legend className="shop-sr">Metode penerimaan</legend>
     <label className="shop-option"><input type="radio" name="shipping" value="pickup" checked={shipping==="pickup"}
       onChange={()=>{setShipping("pickup");setReviewVersion(version=>version+1);}}/>
      <span><strong>Ambil di toko</strong><small>{options.pickup_address||options.store_name}</small></span><b>Gratis</b>
     </label>
     {delivery&&<label className="shop-option"><input type="radio" name="shipping" value="local_delivery" checked={shipping==="local_delivery"}
       onChange={()=>{setShipping("local_delivery");setReviewVersion(version=>version+1);}}/>
      <span><strong>Pengantaran lokal</strong><small>Area {options.delivery_areas.map(area=>area.name).join(", ")}</small></span>
     </label>}
    </fieldset>
    {shipping==="local_delivery"&&<label>Alamat pengantaran
     <select value={address} name="address" required onChange={event=>{setAddress(event.target.value);setReviewVersion(version=>version+1);}}>
      <option value="">Pilih alamat</option>
      {addresses.map(item=><option value={item.id} key={item.id}>{item.label} · {item.address_line}, {item.district}</option>)}
     </select>
     <a href="#tambah-alamat" className="shop-text-link">Tambah alamat</a>
    </label>}
    <label>Voucher <small>(opsional)</small><input name="voucher" value={voucher} maxLength={80}
      onChange={event=>{setVoucher(event.target.value);setReviewVersion(version=>version+1);}}/></label>
    {state.error&&submittedVersion===reviewVersion&&<p role="alert" className="shop-alert">{state.error}</p>}
    <ActionButton pending={pending} secondary disabled={shipping==="local_delivery"&&!address}>{quote?"Hitung ulang":"Tinjau pesanan"}</ActionButton>
   </form>
  </section>
  <section className="shop-card shop-order-summary" aria-label="Rincian pesanan">
   <h2>Rincian pesanan</h2>
   {quote&&<ul className="shop-quote-lines">{quote.items.map(item=><li key={item.cart_item_id}>
    <span>{item.quantity} × {item.name}{item.variant_name&&" · "+item.variant_name}</span>
    <strong>{shopMoney(item.unit_price*item.quantity)}</strong>
   </li>)}</ul>}
   <dl className="shop-totals" aria-live="polite">
    <div><dt>Subtotal barang</dt><dd>{shopMoney(quote?.subtotal??subtotal)}</dd></div>
    {quote&&Number(quote.discount)>0&&<div><dt>Diskon</dt><dd>−{shopMoney(quote.discount)}</dd></div>}
    <div><dt>Ongkir</dt><dd>{quote?shopMoney(quote.shipping):shipping==="pickup"?shopMoney(0):"Dihitung saat ditinjau"}</dd></div>
    {quote&&<div className="shop-total"><dt>Total bayar</dt><dd>{shopMoney(quote.total)}</dd></div>}
   </dl>
   {quote?<OrderPlacement key={state.request} review={state}/>:<p className="shop-muted">Tinjau pesanan untuk melihat total pembayaran sebelum konfirmasi.</p>}
  </section>
 </div>;
}
