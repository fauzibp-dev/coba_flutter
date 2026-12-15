import test from "node:test";
import assert from "node:assert/strict";
import {amount,normalizeItems} from "../lib/pos.mjs";
const i="12345678-1234-1234-1234-123456789abc";
test("POS monetary validation",()=>{assert.equal(amount("12000"),12000);assert.equal(amount("0"),0);for(const x of ["",null,-1,"abc",Infinity,"1.001",1e10])assert.throws(()=>amount(x));assert.throws(()=>amount(0,true));});
test("POS rejects duplicate or malformed basket",()=>{assert.deepEqual(normalizeItems([{inventory_id:i,quantity:2}]),[{inventory_id:i,quantity:2}]);assert.throws(()=>normalizeItems([]));assert.throws(()=>normalizeItems([{inventory_id:i,quantity:0}]));assert.throws(()=>normalizeItems([{inventory_id:i,quantity:1},{inventory_id:i,quantity:2}]));});
