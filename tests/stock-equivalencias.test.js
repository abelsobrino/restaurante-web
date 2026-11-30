import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {runInNewContext} from 'node:vm';
const code=readFileSync(new URL('../src/services/stock.js',import.meta.url),'utf8');
function escenario(saldo=24) {
 const window={}; const m=new Map();
 runInNewContext(code,{window,sessionStorage:{getItem:k=>m.get(k),setItem:(k,v)=>m.set(k,v),removeItem:k=>m.delete(k)},Intl,Date,Map,Set,Object,Number,String,Boolean,JSON});
 const platos=[6,12,24,48].map(f=>({id:f,nombre:`Alitas x${f}`,familia_nombre:'Alitas BBQ',disponible:true,grupo_stock:1,unidades_por_presentacion:f,unidades_stock:saldo,stock_hoy:Math.floor(saldo/f),disponible_hoy:saldo>=f}));
 platos.push({id:99,stock_hoy:2,disponible:true});
 const catalogo={platos,combos:[{id:100,activo:true,items:[{plato_id:6,cantidad:1},{plato_id:12,cantidad:1}]}]};
 return {s:window.LaFondaStock,catalogo};
}
const plato=(id,cantidad=1)=>({id,cantidad,tipo:'PLATO'});
test('24 alitas equivalen a cuatro x6, dos x12 o una x24',()=>{const {s,catalogo}=escenario();for(const [id,n] of [[6,4],[12,2],[24,1]])assert.equal(s.validarProductos([plato(id,n)],catalogo).ok,true);assert.equal(s.validarProductos([plato(48)],catalogo).ok,false);});
test('suma variantes y extras: x12 + 2 x6 sí, x24 + x6 no',()=>{const {s,catalogo}=escenario();assert.equal(s.validarProductos([plato(12),plato(6,2)],catalogo).ok,true);assert.equal(s.validarProductos([plato(24),plato(6)],catalogo).ok,false);assert.equal(s.validarProductos([plato(6,3),{...plato(6,2),extra:'otra salsa'}],catalogo).ok,false);});
test('combos también consumen el mismo saldo',()=>{const {s,catalogo}=escenario();const c={id:100,tipo:'COMBO',cantidad:1};assert.equal(s.validarProductos([c,plato(6)],catalogo).ok,true);assert.equal(s.validarProductos([c,plato(12)],catalogo).ok,false);assert.equal(s.validarProducto({...c,cantidad:2},catalogo).ok,false);});
test('independientes no se mezclan y sus duplicados se suman',()=>{const {s,catalogo}=escenario();assert.equal(s.validarProductos([plato(99,2),plato(24)],catalogo).ok,true);assert.equal(s.validarProductos([plato(99),plato(99,2)],catalogo).ok,false);});
test('saldo después de venta y variantes ocultas',()=>{const {s,catalogo}=escenario(6);assert.equal(s.validarProductos([plato(6)],catalogo).ok,true);assert.equal(s.validarProductos([plato(12)],catalogo).ok,false);catalogo.platos[0].familia_publicada=false;assert.equal(s.validarProductos([plato(6)],catalogo).ok,false);});
test('pollo en cuartos: entero=4, medio=2, cuarto=1',()=>{const {s}=escenario();const catalogo={platos:[1,2,4,6,8].map(f=>({id:f,disponible:true,grupo_stock:2,unidades_por_presentacion:f,unidades_stock:8,stock_hoy:Math.floor(8/f)}))};assert.equal(s.validarProductos([plato(6),plato(2)],catalogo).ok,true);assert.equal(s.validarProductos([plato(6),plato(4)],catalogo).ok,false);});

test('fallo de RPC real impide vender con saldo de caché',async()=>{const {s,catalogo}=escenario(); const window={LaFondaDB:{rpc:async()=>{throw new Error('offline');}}}; const m=new Map(); runInNewContext(code,{window,sessionStorage:{getItem:k=>m.get(k),setItem:(k,v)=>m.set(k,v),removeItem:k=>m.delete(k)},Intl,Date,Map,Set,Object,Number,String,Boolean,JSON}); await window.LaFondaStock.enriquecerCatalogo(catalogo); assert.equal(window.LaFondaStock.validarProductos([plato(6)],catalogo).ok,false);});
