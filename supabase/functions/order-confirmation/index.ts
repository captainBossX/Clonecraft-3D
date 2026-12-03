const siteOrigin = "https://captainbossx.github.io";
const corsHeaders = {
  "Access-Control-Allow-Origin": siteOrigin,
  "Access-Control-Allow-Headers": "authorization, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Vary": "Origin"
};

function response(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {...corsHeaders, "Content-Type": "application/json"}
  });
}

function escapeHtml(value) {
  return String(value ?? "").replace(/[&<>"']/g, character => ({
    "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;"
  })[character]);
}

Deno.serve(async request => {
  const origin = request.headers.get("Origin");
  if (origin && origin !== siteOrigin) return response({error:"Origin not allowed."}, 403);
  if (request.method === "OPTIONS") return new Response("ok", {headers:corsHeaders});
  if (request.method !== "POST") return response({error:"Method not allowed."}, 405);

  const projectUrl = Deno.env.get("SUPABASE_URL");
  const publishableKey = Deno.env.get("SUPABASE_ANON_KEY");
  const resendKey = Deno.env.get("RESEND_API_KEY");
  const sender = Deno.env.get("RESEND_FROM");
  if (!projectUrl || !publishableKey || !resendKey || !sender) {
    return response({error:"Order confirmation email is not configured."}, 503);
  }

  const authorization = request.headers.get("Authorization");
  if (!authorization || !authorization.startsWith("Bearer ")) {
    return response({error:"Sign in to request an order confirmation."}, 401);
  }

  let orderId;
  try {
    const body = await request.json();
    orderId = body && body.order_id;
  } catch {
    return response({error:"Invalid request body."}, 400);
  }
  if (typeof orderId !== "string" || !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(orderId)) {
    return response({error:"A valid order reference is required."}, 400);
  }

  const authHeaders = {apikey:publishableKey, Authorization:authorization};
  let customer;
  try {
    const authResponse = await fetch(`${projectUrl}/auth/v1/user`, {headers:authHeaders});
    if (!authResponse.ok) return response({error:"Your session could not be verified."}, 401);
    customer = await authResponse.json();
  } catch {
    return response({error:"Could not verify your account."}, 502);
  }
  if (!customer || !customer.id) return response({error:"Your session could not be verified."}, 401);

  let order;
  try {
    const query = new URLSearchParams({
      select:"id,user_id,customer_name,customer_email,items,address,shipping_method,est_price,total_price,status,created_at",
      id:`eq.${orderId}`,
      user_id:`eq.${customer.id}`,
      limit:"1"
    });
    const orderResponse = await fetch(`${projectUrl}/rest/v1/orders?${query}`, {headers:authHeaders});
    if (!orderResponse.ok) return response({error:"Could not load this order."}, 502);
    const orders = await orderResponse.json();
    order = Array.isArray(orders) ? orders[0] : null;
  } catch {
    return response({error:"Could not load this order."}, 502);
  }
  if (!order) return response({error:"Order not found."}, 404);

  const items = Array.isArray(order.items) ? order.items : [];
  const itemRows = items.map(item =>
    `<li>${escapeHtml(item.summary || item.option || "Item")} × ${escapeHtml(item.quantity || 1)}${item.est ? ` — ${escapeHtml(item.est)}` : ""}</li>`
  ).join("");
  const reference = escapeHtml(String(order.id).toUpperCase());
  const name = escapeHtml(order.customer_name || "Customer");
  const address = escapeHtml(order.address || "Not provided");
  const method = escapeHtml(order.shipping_method || "Not provided");
  const total = escapeHtml(order.est_price || (order.total_price == null ? "Custom quote" : `$${order.total_price}`));
  let emailResponse;
  try {
    emailResponse = await fetch("https://api.resend.com/emails", {
      method:"POST",
      headers:{Authorization:`Bearer ${resendKey}`, "Content-Type":"application/json"},
      body:JSON.stringify({
        from:sender,
        to:[order.customer_email],
        subject:`Order received: #${reference}`,
        html:`<p>Hello ${name},</p><p>We received your order <strong>#${reference}</strong>.</p><ul>${itemRows}</ul><p>Starting total: ${total}</p><p>Delivery method: ${method}<br>Delivery address: ${address}</p><p>Track your order in <a href="https://captainbossx.github.io/Clonecraft-3D/#/profile">your account</a>.</p>`,
        text:`Hello ${order.customer_name || "Customer"},\n\nWe received order #${reference}.\n${items.map(item => `${item.summary || item.option || "Item"} x ${item.quantity || 1}${item.est ? ` — ${item.est}` : ""}`).join("\n")}\nStarting total: ${order.est_price || (order.total_price == null ? "Custom quote" : `$${order.total_price}`)}\nDelivery method: ${order.shipping_method || "Not provided"}\nDelivery address: ${order.address || "Not provided"}\n\nTrack your order: https://captainbossx.github.io/Clonecraft-3D/#/profile`
      })
    });
  } catch {
    console.error("Could not reach the email provider.");
    return response({error:"The order was saved, but its confirmation email could not be sent."}, 502);
  }
  if (!emailResponse.ok) {
    console.error("Email provider rejected an order confirmation.", emailResponse.status);
    return response({error:"The order was saved, but its confirmation email could not be sent."}, 502);
  }
  return response({sent:true});
});
