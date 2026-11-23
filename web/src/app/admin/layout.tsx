import { Suspense } from "react";
import { redirect } from "next/navigation";
import { createClient } from "@/lib/supabase/server";
import SignOutButton from "./sign-out-button";
import { connection } from "next/server";

const ROLE_LABELS: Record<string, string> = { admin: "مدير", coordinator: "منسق" };

// Real permission check: only active admins and coordinators get past this point.
async function AdminGate({ children }: { children: React.ReactNode }) {
    await connection();
const supabase = await createClient();
  const { data } = await supabase.auth.getUser();
  const user = data.user;
  if (!user) redirect("/login");

  const { data: profile } = await supabase
    .from("profiles")
    .select("role, is_active")
    .eq("id", user.id)
    .maybeSingle();

  const allowed = !!profile && profile.is_active && ["admin", "coordinator"].includes(profile.role);

  if (!allowed) {
    return (
      <div className="mx-auto max-w-md py-24 text-center">
        <h1 className="mb-2 text-xl font-bold">لا تملك صلاحية الدخول</h1>
        <p className="mb-6 text-sm opacity-70">هذا الحساب غير مفعّل كمدير أو منسق.</p>
        <SignOutButton />
      </div>
    );
  }

  return (
    <>
      <header className="mb-8 flex items-center justify-between border-b border-black/10 pb-4 dark:border-white/20">
        <div>
          <h1 className="text-xl font-bold">لوحة الإدارة</h1>
          <p className="text-sm opacity-70" dir="ltr">
            {user.email} · {ROLE_LABELS[profile!.role]}
          </p>
        </div>
        <SignOutButton />
      </header>
      {children}
    </>
  );
}

export default function AdminLayout({ children }: { children: React.ReactNode }) {
  return (
    <div dir="rtl" className="mx-auto max-w-5xl px-4 py-8">
      <Suspense fallback={<p>جاري التحميل...</p>}>
        <AdminGate>{children}</AdminGate>
      </Suspense>
    </div>
  );
}
