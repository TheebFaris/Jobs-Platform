"use client";

import { useRouter } from "next/navigation";
import { createClient } from "@/lib/supabase/browser";

export default function SignOutButton() {
  const router = useRouter();
  return (
    <button
      onClick={async () => {
        await createClient().auth.signOut();
        router.replace("/login");
        router.refresh();
      }}
      className="rounded-lg border border-black/20 px-3 py-1 text-sm dark:border-white/30"
    >
      تسجيل الخروج
    </button>
  );
}
