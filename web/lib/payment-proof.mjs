// Browser file MIME is untrusted. Validate supported byte signatures and cap Vercel request size.
export const MAX_PROOF_BYTES=3*1024*1024;
export function proofType(bytes,mime){if(!(bytes instanceof Uint8Array)||bytes.length<8||bytes.length>MAX_PROOF_BYTES)throw Error("Bukti maksimal 3 MB dan tidak boleh kosong.");
 const match=(offset,pattern)=>pattern.every((v,i)=>bytes[offset+i]===v);
 if(mime==="image/jpeg"&&match(0,[255,216,255]))return {mime,ext:"jpg"};
 if(mime==="image/png"&&match(0,[137,80,78,71,13,10,26,10]))return {mime,ext:"png"};
 if(mime==="image/webp"&&match(0,[82,73,70,70])&&match(8,[87,69,66,80]))return {mime,ext:"webp"};
 if(mime==="application/pdf"&&match(0,[37,80,68,70,45]))return {mime,ext:"pdf"};
 throw Error("Format berkas tidak sesuai. Gunakan JPG, PNG, WebP atau PDF.");}
