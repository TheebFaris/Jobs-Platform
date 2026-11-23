"use client";

import { useState } from "react";
import { useRouter } from "next/navigation";
import { createClient } from "@/lib/supabase/browser";

export default function LoginPage() {
  const router = useRouter();
  const [email, setEmail] = useState("");
  const [password, setPassword] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [loading, setLoading] = useState(false);

  async function onSubmit(e: React.FormEvent) {
    e.preventDefault();
    setError(null);
    setLoading(true);
    const supabase = createClient();
    const { error } = await supabase.auth.signInWithPassword({ email: email.trim(), password });
    if (error) {
      if (error.code === "invalid_credentials") {
        setError("البريد الإلكتروني أو كلمة السر غير صحيحة.");
      } else if (error.code === "email_not_confirmed") {
        setError("لم يتم تأكيد هذا الحساب بعد. فعّل خيار التأكيد التلقائي من Supabase.");
      } else {
        // Technical problem (wrong keys, network, disabled provider...): show the real reason so it can be fixed.
        setError(`تعذّر تسجيل الدخول: ${error.message}`);
      }
      setLoading(false);
      return;
    }
    router.replace("/admin");
    router.refresh();
  }

  return (
    <main dir="rtl" className="mx-auto flex min-h-screen max-w-sm flex-col justify-center px-4">
      <h1 className="mb-1 text-2xl font-bold">تسجيل دخول الإدارة</h1>
      <p className="mb-6 text-sm opacity-70">للمدراء والمنسقين فقط.</p>
      <form onSubmit={onSubmit} className="flex flex-col gap-4">
        <label className="flex flex-col gap-1 text-sm">
          البريد الإلكتروني
          <input
            type="email"
            required
            autoComplete="username"
            dir="ltr"
            value={email}
            onChange={(e) => setEmail(e.target.value)}
            className="rounded-lg border border-black/20 bg-transparent px-3 py-2 dark:border-white/30"
          />
        </label>
        <label className="flex flex-col gap-1 text-sm">
          كلمة السر
          <input
            type="password"
            required
            autoComplete="current-password"
            dir="ltr"
            value={password}
            onChange={(e) => setPassword(e.target.value)}
            className="rounded-lg border border-black/20 bg-transparent px-3 py-2 dark:border-white/30"
          />
        </label>
        {error && <p className="text-sm text-red-600">{error}</p>}
        <button
          type="submit"
          disabled={loading}
          className="rounded-lg bg-foreground px-4 py-2 font-medium text-background disabled:opacity-60"
        >
          {loading ? "جاري الدخول..." : "دخول"}
        </button>
      </form>
    </main>
  );
}
