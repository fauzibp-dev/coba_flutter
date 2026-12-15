"use client";
import {useFormStatus} from "react-dom";
export function Submit({children,pendingLabel="Menyimpan…",disabled=false}){const {pending}=useFormStatus();return <button type="submit" disabled={pending||disabled} aria-busy={pending}>{pending?pendingLabel:children}</button>;}
