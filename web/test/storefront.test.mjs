import test from "node:test";
import assert from "node:assert/strict";
import {buyOptions,normalizedPhone,parseGuestCart,shopQuantity,shopReturn} from "../lib/storefront.mjs";

const a="00000000-0000-4000-8000-000000000001",b="00000000-0000-4000-8000-000000000002";
test("shopping redirects stay within supported customer and admin routes",()=>{
 assert.equal(shopReturn("/checkout"),"/checkout");
 assert.equal(shopReturn("/orders/"+a),"/orders/"+a);
 for(const url of ["//other.example","https://other.example","/\\other.example","/marketplace/../admin","/cart?next=//other.example","/admin/unknown"]){
  assert.equal(shopReturn(url),"/marketplace");
 }
});
test("guest basket rejects forged quantities and duplicate product-variant pairs",()=>{
 const item={product_id:a,variant_id:null,quantity:2};
 const serial=items=>JSON.stringify({request_id:b,items});
 assert.deepEqual(parseGuestCart(serial([item])),{request_id:b,items:[item]});
 assert.equal(parseGuestCart(serial([item,item])),null);
 assert.equal(parseGuestCart(serial([{...item,quantity:"2"}])),null);
 assert.equal(parseGuestCart(serial([{...item,quantity:100}])),null);
});
test("product options read stock by active variant and preserve zero-price overrides",()=>{
 assert.deepEqual(buyOptions({price:15000,inventory:[{variant_id:null,available_qty:4}]}),[
  {id:null,name:"",price:15000,stock:4},
 ]);
 const variants=buyOptions({price:15000,product_variants:[{id:a,name:"A",is_active:true,price_override:0},{id:b,is_active:false}],
  inventory:[{variant_id:a,available_qty:200}]});
 assert.deepEqual(variants,[{id:a,name:"A",price:0,stock:99}]);
});
test("checkout fields accept bounded quantities and normalize Indonesian phone formatting",()=>{
 assert.equal(shopQuantity("99"),99);
 assert.equal(shopQuantity("0",{allowZero:true}),0);
 assert.throws(()=>shopQuantity(""));
 assert.throws(()=>shopQuantity("100"));
 assert.equal(normalizedPhone("+62 812-0000-0012"),"+6281200000012");
 assert.throws(()=>normalizedPhone("call me"));
});
