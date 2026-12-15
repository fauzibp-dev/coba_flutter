import {session,paymentProofUrl} from "../../../../lib/server.js";
export const dynamic="force-dynamic";
const headers={"cache-control":"private, no-store","referrer-policy":"no-referrer","x-content-type-options":"nosniff"};
export async function GET(_request,{params}){if(!await session())return new Response("Silakan masuk terlebih dahulu.",{status:401,headers});try{const {id}=await params;const url=await paymentProofUrl(id);return new Response(null,{status:303,headers:{...headers,location:url}});}catch{return new Response("Bukti pembayaran tidak ditemukan, belum tersedia, atau akses ditolak.",{status:404,headers});}}
