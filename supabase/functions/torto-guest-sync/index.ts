const origins = new Set(["https://torto-alpha.vercel.app","https://torto-pragati11920-debug.vercel.app"]);
const encoder = new TextEncoder();
const maxPayload=450000;
const table="torto_guest_state";
Deno.serve(async req => {
  const origin=req.headers.get("origin")||"";
  const cors:Record<string,string>={"Vary":"Origin","Access-Control-Allow-Headers":"apikey, content-type, x-torto-device","Access-Control-Allow-Methods":"POST, OPTIONS","Cache-Control":"no-store"};
  if(origins.has(origin))cors["Access-Control-Allow-Origin"]=origin;
  const reply=(body:unknown,status=200)=>new Response(JSON.stringify(body),{status,headers:{...cors,"Content-Type":"application/json"}});
  if(origin&&!origins.has(origin))return reply({error:"Origin not allowed"},403);
  if(req.method==="OPTIONS")return new Response(null,{status:204,headers:cors});
  if(req.method!=="POST")return reply({error:"Method not allowed"},405);
  const credential=req.headers.get("x-torto-device")||"";
  if(!/^[0-9a-f]{64}$/.test(credential))return reply({error:"Invalid device credential"},401);
  let payload:any;
  try{const text=await req.text();if(encoder.encode(text).length>maxPayload)return reply({error:"Payload too large"},413);payload=JSON.parse(text)}catch{return reply({error:"Invalid JSON"},400)}
  if(!payload||!["load","save"].includes(payload.action))return reply({error:"Invalid action"},400);
  const hash=Array.from(new Uint8Array(await crypto.subtle.digest("SHA-256",encoder.encode(credential))),byte=>byte.toString(16).padStart(2,"0")).join("");
  const url=Deno.env.get("SUPABASE_URL");
  let key:string|undefined;
  try{key=Object.values(JSON.parse(Deno.env.get("SUPABASE_SECRET_KEYS")||"{}"))[0] as string|undefined}catch{}
  key=key||Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if(!url||!key)return reply({error:"Database configuration unavailable"},503);
  const headers:Record<string,string>={"apikey":key,"Content-Type":"application/json"};if(!key.startsWith("sb_secret_"))headers.Authorization="Bearer "+key;
  const endpoint=url+"/rest/v1/"+table;
  const filter="?device_hash=eq."+hash;
  const read=async()=>{const r=await fetch(endpoint+filter+"&select=state,revision,updated_at",{headers});if(!r.ok)throw new Error("read failed");return (await r.json())[0]??null};
  try{
    if(payload.action==="load")return reply({record:await read()});
    const {state,revision}=payload;
    if(!state||typeof state!=="object"||Array.isArray(state)||state.version!==1||!Number.isSafeInteger(revision)||revision<1||revision>Date.now()+86400000)return reply({error:"Invalid state or revision"},400);
    const row={state,revision,updated_at:new Date().toISOString()};
    const updated=await fetch(endpoint+filter+"&revision=lt."+revision,{method:"PATCH",headers:{...headers,Prefer:"return=representation"},body:JSON.stringify(row)});
    if(!updated.ok)throw new Error("update failed");
    if((await updated.json()).length)return reply({ok:true,revision});
    const created=await fetch(endpoint+"?on_conflict=device_hash",{method:"POST",headers:{...headers,Prefer:"resolution=ignore-duplicates,return=representation"},body:JSON.stringify({device_hash:hash,...row})});
    if(!created.ok)throw new Error("insert failed");
    if((await created.json()).length)return reply({ok:true,revision});
    const existing=await read();
    if(existing&&existing.revision===revision)return reply({ok:true,revision});
    return reply({error:"Newer state already exists",revision:existing?.revision??0},409);
  }catch{return reply({error:"Database unavailable"},503)}
});
