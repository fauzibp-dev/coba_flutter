import test from "node:test";
import assert from "node:assert/strict";
import {isAllowed,id,quantity,choice,landing,defaults,query} from "../lib/contracts.mjs";
const u="12345678-1234-1234-1234-123456789abc";
test("private preview denies empty and nonmatching allowlist",()=>{assert.equal(isAllowed(u,""),false);assert.equal(isAllowed(u,"bad"),false);assert.equal(isAllowed(u,u),true);assert.equal(isAllowed("bad","bad"),false);});
test("input guards reject invalid mutation inputs",()=>{assert.throws(()=>id("bad"));assert.throws(()=>quantity(-1));assert.throws(()=>quantity(1.5));assert.throws(()=>choice("other",["cod"]));assert.equal(quantity(0),0);});
test("landing only accepts known text fields",()=>{assert.equal(landing({title:42}).title,defaults.title);assert.equal(landing({title:"Judul",extra:"secret"}).extra,undefined);});
test("query encodes parameters",()=>{assert.equal(new URLSearchParams(query("orders",{select:"id,order_number"}).split("?")[1]).get("select"),"id,order_number");});
