import { Suspense } from "react";
import { connection } from "next/server";
import { createClient } from "@/lib/supabase/server";

const OPEN_STATUSES = ["submitted", "matching", "shortlist_sent", "interviews"];
const DAY = 24 * 60 * 60 * 1000;

function Card({ title, value, note }: { title: string; value: string | number; note: string }) {
  return (
    <div className="rounded-xl border border-black/10 p-5 dark:border-white/20">
      <p className="text-sm opacity-70">{title}</p>
      <p className="my-2 text-4xl font-bold">{value}</p>
      <p className="text-sm opacity-70">{note}</p>
    </div>
  );
}

async function Stats() {
  // Reading the clock is request-time work, so we mark this part as dynamic first.
  await connection();
  const sb = await createClient();
  const now = new Date();
  const weekStart = new Date(now.getFullYear(), now.getMonth(), now.getDate() - now.getDay());
  const weekEnd = new Date(weekStart.getTime() + 7 * DAY);
  const monthStart = new Date(now.getFullYear(), now.getMonth(), 1);

  const count = (q: PromiseLike<{ count: number | null; error: { message: string } | null }>) => q;

  const [pending, open, weekInterviews, done, candNo, compNo, hires] = await Promise.all([
    count(sb.from("companies").select("*", { count: "exact", head: true }).eq("status", "pending")),
    sb.from("hiring_requests").select("id").in("status", OPEN_STATUSES),
    count(
      sb.from("interviews").select("*", { count: "exact", head: true })
        .gte("starts_at", weekStart.toISOString()).lt("starts_at", weekEnd.toISOString()),
    ),
    count(sb.from("interviews").select("*", { count: "exact", head: true }).eq("status", "done")),
    count(sb.from("interviews").select("*", { count: "exact", head: true }).eq("status", "candidate_no_show")),
    count(sb.from("interviews").select("*", { count: "exact", head: true }).eq("status", "company_no_show")),
    sb.from("nominations").select("request_id, hired_at").eq("status", "hired").gte("hired_at", monthStart.toISOString()),
  ]);

  const firstError = [pending, open, weekInterviews, done, candNo, compNo, hires].find((r) => r.error)?.error;
  if (firstError) {
    return <p className="text-red-600">تعذّر تحميل الأرقام: {firstError.message}</p>;
  }

  // Open requests and how many have no nominations yet
  const openIds: string[] = (open.data ?? []).map((r: { id: string }) => r.id);
  let withoutNominations = openIds.length;
  if (openIds.length > 0) {
    const { data: noms } = await sb.from("nominations").select("request_id").in("request_id", openIds);
    const nominated = new Set((noms ?? []).map((n: { request_id: string }) => n.request_id));
    withoutNominations = openIds.filter((id) => !nominated.has(id)).length;
  }

  // Attendance rate over all finished interviews
  const finished = (done.count ?? 0) + (candNo.count ?? 0) + (compNo.count ?? 0);
  const attendance = finished > 0 ? Math.round(((done.count ?? 0) / finished) * 100) : null;

  // Hires this month and the average days from request to hire
  const hireRows: { request_id: string; hired_at: string }[] = hires.data ?? [];
  let avgDays: number | null = null;
  if (hireRows.length > 0) {
    const { data: reqs } = await sb
      .from("hiring_requests").select("id, submitted_at").in("id", hireRows.map((h) => h.request_id));
    const submitted = new Map((reqs ?? []).map((r: { id: string; submitted_at: string | null }) => [r.id, r.submitted_at]));
    const spans = hireRows
      .map((h) => {
        const s = submitted.get(h.request_id);
        return s ? (new Date(h.hired_at).getTime() - new Date(s).getTime()) / DAY : null;
      })
      .filter((x): x is number => x !== null && x >= 0);
    if (spans.length > 0) avgDays = Math.round((spans.reduce((a, b) => a + b, 0) / spans.length) * 10) / 10;
  }

  return (
    <div className="grid gap-4 sm:grid-cols-2">
      <Card title="شركات بانتظار الاعتماد" value={pending.count ?? 0} note="تحتاج مراجعة السجل التجاري" />
      <Card title="طلبات مفتوحة" value={openIds.length} note={`منها ${withoutNominations} بلا ترشيحات بعد`} />
      <Card
        title="مقابلات هذا الأسبوع"
        value={weekInterviews.count ?? 0}
        note={attendance === null ? "نسبة الحضور: لا بيانات بعد" : `نسبة الحضور: ${attendance}%`}
      />
      <Card
        title="توظيفات ناجحة هذا الشهر"
        value={hireRows.length}
        note={avgDays === null ? "متوسط الوقت: لا بيانات بعد" : `متوسط الوقت من الطلب للتوظيف: ${avgDays} يوم`}
      />
    </div>
  );
}

export default function AdminHome() {
  return (
    <Suspense fallback={<p>جاري تحميل الأرقام...</p>}>
      <Stats />
    </Suspense>
  );
}