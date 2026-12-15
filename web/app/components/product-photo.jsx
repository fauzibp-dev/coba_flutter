"use client";
import {useState} from "react";
import {productImageUrls} from "../../lib/product-media.mjs";
function ImageAttempt({urls,name}){const [attempt,setAttempt]=useState(0);return urls[attempt]?<img key={urls[attempt]} src={urls[attempt]} alt={name} loading="lazy" referrerPolicy="no-referrer" onError={()=>setAttempt(i=>i+1)}/>:<div className="placeholder"><img className="ui-icon" src="/icons/photo.svg" width="32" height="32" alt="" aria-hidden="true"/><span>{urls.length?"Foto sementara tidak dapat dimuat":"Foto produk belum tersedia"}</span></div>;}
export function ProductPhoto({product}){const urls=productImageUrls(product);return <ImageAttempt key={urls.join("|")} urls={urls} name={product.name}/>;}
