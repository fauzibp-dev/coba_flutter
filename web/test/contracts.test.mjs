import test from "node:test";
import assert from "node:assert/strict";
import {isAllowed,id,quantity,choice,landing,defaults,query,catalogFilters,paymentProofKey,secureMediaUrl} from "../lib/contracts.mjs";
const u="12345678-1234-1234-1234-123456789abc";
test("private preview denies empty and nonmatching allowlist",()=>{assert.equal(isAllowed(u,""),false);assert.equal(isAllowed(u,"bad"),false);assert.equal(isAllowed(u,u),true);assert.equal(isAllowed("bad","bad"),false);});
test("input guards reject invalid mutation inputs",()=>{assert.throws(()=>id("bad"));assert.throws(()=>quantity(-1));assert.throws(()=>quantity(1.5));assert.throws(()=>choice("other",["cod"]));assert.equal(quantity(0),0);});
test("landing only accepts known text fields",()=>{assert.equal(landing({title:42}).title,defaults.title);assert.equal(landing({title:"Judul",extra:"secret"}).extra,undefined);});
test("query encodes parameters",()=>{assert.equal(new URLSearchParams(query("orders",{select:"id,order_number"}).split("?")[1]).get("select"),"id,order_number");});

test("catalog filters before paging with stable order",()=>{const c=catalogFilters({q:"Beras",category:u,page:"2"});assert.equal(c.params.name,"ilike.*Beras*");assert.equal(c.params.category_id,"eq."+u);assert.equal(c.params.offset,"24");assert.equal(c.params.limit,"25");assert.equal(c.params.order,"created_at.desc,id.asc");});
test("catalog rejects filter syntax and invalid paging",()=>{const c=catalogFilters({q:"x*,or.(id)",category:"invalid",page:"-9"});assert.equal(c.cat,"");assert.equal(c.page,1);assert.equal(c.term,"x or id");assert.equal(catalogFilters({page:"999999"}).page,1000);});

test("payment proof keys must match owner and order; reject traversal and executable types",()=>{const o="aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa";assert.equal(paymentProofKey(u+"/"+o+"/proof.pdf",u,o),u+"/"+o+"/proof.pdf");assert.throws(()=>paymentProofKey(u+"/"+o+"/../a.pdf",u,o));assert.throws(()=>paymentProofKey(u+"/"+o+"/x.html",u,o));assert.throws(()=>paymentProofKey(o+"/"+o+"/x.pdf",u,o));assert.throws(()=>secureMediaUrl("http://example.com/x"));assert.throws(()=>secureMediaUrl("https://a:b@example.com/x"));assert.equal(secureMediaUrl("https://example.com/x"),"https://example.com/x");});
