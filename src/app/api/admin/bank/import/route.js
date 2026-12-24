import { getBearerToken, getUser } from "@/lib/server/auth";
import { extractStoragePathsFromRows, rewriteBankImportImages } from "@/lib/server/bank-import-images.mjs";

const reply = (body, status = 200) =>
  Response.json(body, { status, headers: { "Cache-Control": "no-store" } });

const ALLOWED_ACTIONS = new Set([
  "metadata",
  "check_batch",
  "batch_rows",
  "import",
  "delete_batch",
]);

export async function POST(request) {
  try {
    const identity = await getUser(getBearerToken(request));
    if (!identity) return reply({ message: "Sesi tidak valid." }, 401);

    const { data: profile, error: profileError } = await identity.supabase
      .from("profiles")
      .select("account_type, account_status")
      .eq("id", identity.user.id)
      .single();

    if (
      profileError ||
      profile?.account_type !== "ADMIN" ||
      profile.account_status !== "active"
    ) {
      return reply({ message: "Hanya akun ADMIN aktif." }, 403);
    }

    const body = await request.json();
    if (
      !body ||
      typeof body !== "object" ||
      Array.isArray(body) ||
      !ALLOWED_ACTIONS.has(body.action)
    ) {
      return reply({ message: "Tindakan tidak valid." }, 400);
    }

    const { action, ...payload } = body;
    let storagePathsToDelete = [];
    if (action === "delete_batch" && payload.batch_id) {
      const { data: batchData } = await identity.supabase.rpc("admin_bank_import", {
        p_action: "batch_rows",
        p_payload: { batch_id: payload.batch_id },
      });
      storagePathsToDelete = extractStoragePathsFromRows(batchData?.rows || []);
    }
    if (action === "import" && Array.isArray(payload.rows)) {
      payload.rows = await rewriteBankImportImages(payload.rows, {
        supabase: identity.supabase,
        userId: identity.user.id,
      });
    }
    const { data, error } = await identity.supabase.rpc("admin_bank_import", {
      p_action: action,
      p_payload: payload,
    });

    if (error) {
      const status =
        error.code === "42501"
          ? 403
          : error.code === "23505" || error.code === "40001"
            ? 409
            : 400;
      return reply({ message: error.message }, status);
    }

    if (action === "delete_batch" && storagePathsToDelete.length > 0) {
      await identity.supabase.storage.from("avatars").remove(storagePathsToDelete);
    }

    return reply(data);
  } catch (error) {
    return reply({ message: error.message || "Permintaan gagal." }, 400);
  }
}
