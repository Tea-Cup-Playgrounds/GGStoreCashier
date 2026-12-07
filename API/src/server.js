require("dotenv").config();

const express = require("express");
const http = require("http");
const socketIO = require("socket.io");
const helmet = require("helmet");
const cors = require("cors");
const { apiRateLimit } = require("./middleware/rateLimit");
const cookieParser = require("cookie-parser");
const morgan = require("morgan");
const path = require("path");
const ngrok = require("@ngrok/ngrok");
const bcrypt = require("bcrypt");
const jwt = require("jsonwebtoken");
const pool = require("./db");
const { loadAccess } = require("./services/access");
const { ensureUploadDirs } = require("./utils/upload");
const { liveEvents } = require("./services/live");
const { startShiftScheduler } = require("./services/shifts");
const { startAttendanceScheduler } = require("./services/attendance");

// Track ngrok public URL
let ngrokUrl = null;

const authRoutes = require("./routes/auth");
const userRoutes = require("./routes/users");
const categoryRoutes = require("./routes/categories");
const dashboardRoutes = require("./routes/dashboard");
const voucherRoutes = require("./routes/vouchers");
const analyticsRoutes = require("./routes/analytics");
const accessRoutes = require("./routes/access");
const locationRoutes = require("./routes/locations");
const catalogRoutes = require("./routes/catalog");
const stockRoutes = require("./routes/stock");
const purchasingRoutes = require("./routes/purchasing");
const transferRoutes = require("./routes/transfers");
const opnameRoutes = require("./routes/opnames");
const customerRoutes = require("./routes/customers");
const cashSessionRoutes = require("./routes/cash_sessions");
const salesRoutes = require("./routes/sales");
const accountingRoutes = require("./routes/accounting");
const expenseRoutes = require("./routes/expenses");
const pulsaDepositRoutes = require("./routes/pulsa_deposit");
const attendanceRoutes = require("./routes/attendance");
const reportRoutes = require("./routes/reports");

const app = express();
const server = http.createServer(app);

// Ensure upload directories exist
ensureUploadDirs();

// CORS configuration for Flutter web
const corsOrigins = process.env.CORS_ORIGIN
  ? process.env.CORS_ORIGIN.split(",").map((origin) => origin.trim())
  : ["http://localhost:3000"];

// Socket.IO setup with CORS
const io = socketIO(server, {
  cors: {
    origin: function (origin, callback) {
      // Allow requests with no origin (like mobile apps)
      if (!origin) return callback(null, true);

      // In development, allow all localhost and 127.0.0.1 origins
      if (process.env.NODE_ENV === "development") {
        if (origin.includes("localhost") || origin.includes("127.0.0.1")) {
          return callback(null, true);
        }
      }

      // Check against configured origins
      if (corsOrigins.includes(origin)) {
        return callback(null, true);
      }

      return callback(null, false);
    },
    credentials: true,
    methods: ["GET", "POST"],
  },
});

// Socket.IO clients authenticate with their API token (handshake auth.token or Authorization header).
io.use(async (socket, next) => {
  try {
    const header = socket.handshake.headers.authorization;
    const token = socket.handshake.auth?.token || (header && header.split(" ")[1]);
    if (!token) return next(new Error("unauthorized"));
    const decoded = jwt.verify(token, process.env.JWT_SECRET);
    if (decoded.purpose) return next(new Error("unauthorized")); // e.g. docs sessions are not API tokens
    const [users] = await pool.execute("SELECT id, is_active FROM users WHERE id = ?", [decoded.userId]);
    if (users.length === 0 || !users[0].is_active) return next(new Error("unauthorized"));
    socket.data.userId = users[0].id;
    next();
  } catch {
    next(new Error("unauthorized"));
  }
});

// Socket.IO connection handling
io.on("connection", (socket) => {
  console.log("Client connected:", socket.id);

  // Room "branch-<id>" carries a location's live events; "branch-0" carries every location's and
  // is only for users whose access covers all locations. Access is re-read on each join.
  socket.on("join-branch", async (branchId) => {
    try {
      const id = Number(branchId);
      if (!Number.isInteger(id) || id < 0) return;
      const access = await loadAccess(pool, socket.data.userId);
      const scope = access.locationsForAny("sales.create", "reports.view_location");
      const allowed = id === 0 ? scope === null : scope === null || scope.includes(id);
      if (!allowed) return;
      socket.join(`branch-${id}`);
      console.log(`Socket ${socket.id} joined branch-${id}`);
    } catch (err) {
      console.error("join-branch error:", err.message);
    }
  });

  // Leave branch room
  socket.on("leave-branch", (branchId) => {
    socket.leave(`branch-${branchId}`);
    console.log(`Socket ${socket.id} left branch-${branchId}`);
  });

  socket.on("disconnect", () => {
    console.log("Client disconnected:", socket.id);
  });
});

// Make io accessible to routes
app.set("io", io);

// Live updates: changes announced after each successful request (services/live.js).
app.use(liveEvents(io));

// Middleware
app.use(
  helmet({
    crossOriginEmbedderPolicy: false,
    contentSecurityPolicy: {
      directives: {
        defaultSrc: ["'self'"],
        scriptSrc: ["'self'"],
        styleSrc: ["'self'", "'unsafe-inline'", "https://fonts.googleapis.com"],
        fontSrc: ["'self'", "https://fonts.gstatic.com"],
        imgSrc: ["'self'", "data:"],
        connectSrc: ["'self'", "ws:", "wss:"],
      },
    },
  }),
);

app.use(
  cors({
    origin: function (origin, callback) {
      // Allow requests with no origin (like mobile apps or curl requests)
      if (!origin) return callback(null, true);

      // In development, allow all localhost and 127.0.0.1 origins
      if (process.env.NODE_ENV === "development") {
        if (origin.includes("localhost") || origin.includes("127.0.0.1")) {
          return callback(null, true);
        }
      }

      // Check against configured origins
      if (corsOrigins.includes(origin)) {
        return callback(null, true);
      }

      // Log rejected origins for debugging
      console.log("CORS rejected origin:", origin);
      return callback(new Error("Not allowed by CORS"));
    },
    credentials: true,
    methods: ["GET", "POST", "PUT", "DELETE", "OPTIONS"],
    allowedHeaders: ["Content-Type", "Authorization", "Cookie", "ngrok-skip-browser-warning"],
  }),
);
// Goods receipts and stock counts from the back-office carry hundreds of lines/IMEIs.
app.use(
  express.json({
    limit: "1mb",
  }),
);
// Express 5 leaves req.body undefined when a request has no body (Express 4 gave {}). Routes read
// optional fields such as req.body.date, and the app posts actions like "send transfer" or
// "post receipt" without a body, so keep the Express 4 behaviour.
app.use((req, _res, next) => {
  if (req.body === undefined) req.body = {};
  next();
});
app.use(cookieParser());
app.use(morgan("dev"));

// Serve public image folders only. Attendance photos (absensi) and temp uploads are not public.
for (const folder of ["products", "categories", "thumbnails"]) {
  app.use(`/uploads/${folder}`, express.static(path.join(__dirname, "../uploads", folder)));
}

// Serve public assets (api-docs.js, favicon, etc.)
app.use(express.static(path.join(__dirname, "public")));

// Serve web backoffice at /office/
app.use("/office", express.static(path.join(__dirname, "../../web/dist")));

// Suppress favicon 404
app.get("/favicon.ico", (req, res) => res.status(204).end());

// Trust proxy — required when running behind ngrok or any reverse proxy
// '1' means trust the first hop (ngrok -> your server)
app.set("trust proxy", 1);

// Per signed-in user (per IP without a token); see middleware/rateLimit.js.
app.use(apiRateLimit);

// Routes
app.use("/api/auth", authRoutes);
app.use("/api/users", userRoutes);
app.use("/api/categories", categoryRoutes);
app.use("/api/dashboard", dashboardRoutes);
app.use("/api/vouchers", voucherRoutes);
app.use("/api/analytics", analyticsRoutes);
app.use("/api/access", accessRoutes);
app.use("/api/locations", locationRoutes);
app.use("/api/catalog", catalogRoutes);
app.use("/api/stock", stockRoutes);
app.use("/api/purchasing", purchasingRoutes);
app.use("/api/transfers", transferRoutes);
app.use("/api/opnames", opnameRoutes);
app.use("/api/customers", customerRoutes);
app.use("/api/cash-sessions", cashSessionRoutes);
app.use("/api/sales", salesRoutes);
app.use("/api/accounting", accountingRoutes);
app.use("/api/expenses", expenseRoutes);
app.use("/api/pulsa-deposit", pulsaDepositRoutes);
app.use("/api/attendance", attendanceRoutes);
app.use("/api/reports", reportRoutes);

// SPA fallback for /office/* routes - serve index.html for client-side routing
app.get(/^\/office(\/.*)?$/, (req, res) => {
  res.sendFile(path.join(__dirname, "../../web/dist/index.html"));
});

// ── Docs session middleware ───────────────────────────────────────────────────
const DOCS_SESSION_COOKIE = "docs_session";

const docsLoginAttempts = new Map();
const DOCS_MAX_ATTEMPTS = 5;
const DOCS_LOCKOUT_MS = 15 * 60 * 1000;

function isDocsLockedOut(ip) {
  const rec = docsLoginAttempts.get(ip);
  if (!rec) return false;
  return rec.count >= DOCS_MAX_ATTEMPTS && rec.lockedUntil > Date.now();
}

function recordDocsFailure(ip) {
  const rec = docsLoginAttempts.get(ip) || { count: 0, lockedUntil: 0 };
  rec.count += 1;
  if (rec.count >= DOCS_MAX_ATTEMPTS) rec.lockedUntil = Date.now() + DOCS_LOCKOUT_MS;
  docsLoginAttempts.set(ip, rec);
}

// The docs are for owners only; ownership is re-checked on every request.
async function requireDocsSession(req, res, next) {
  const token = req.cookies[DOCS_SESSION_COOKIE];
  if (!token) return res.redirect("/api/docs/login");
  try {
    const decoded = jwt.verify(token, process.env.JWT_SECRET);
    const [users] = decoded.purpose === "docs"
      ? await pool.execute("SELECT is_active FROM users WHERE id = ?", [decoded.userId])
      : [[]];
    if (users.length === 0 || !users[0].is_active || !(await loadAccess(pool, decoded.userId)).isOwner) {
      res.clearCookie(DOCS_SESSION_COOKIE);
      return res.redirect("/api/docs/login");
    }
    next();
  } catch {
    res.clearCookie(DOCS_SESSION_COOKIE);
    return res.redirect("/api/docs/login");
  }
}

// Docs login page
app.get("/api/docs/login", (req, res) => {
  res.sendFile(path.join(__dirname, "views", "docs-login.html"));
});

// Docs login POST
app.post("/api/docs/login", async (req, res) => {
  const clientIP = req.ip;
  if (isDocsLockedOut(clientIP)) {
    const rec = docsLoginAttempts.get(clientIP);
    const mins = Math.ceil((rec.lockedUntil - Date.now()) / 60000);
    return res.status(429).json({ error: `Too many attempts. Try again in ${mins} minute(s).` });
  }

  const { username, password, remember } = req.body;
  if (!username || !password) {
    return res.status(400).json({ error: "Username and password are required" });
  }

  try {
    const [users] = await pool.execute("SELECT id, username, password, is_active FROM users WHERE username = ?", [username]);

    const user = users[0];
    const valid = user && (await bcrypt.compare(password, user.password));

    if (!valid || !user.is_active || !(await loadAccess(pool, user.id)).isOwner) {
      recordDocsFailure(clientIP);
      return res.status(401).json({ error: "Invalid credentials or insufficient permissions" });
    }

    docsLoginAttempts.delete(clientIP);

    const maxAge = remember ? 24 * 60 * 60 * 1000 : undefined; // 1 day or session
    const expiresIn = remember ? "1d" : "8h";

    const token = jwt.sign(
      { userId: user.id, username: user.username, purpose: "docs" },
      process.env.JWT_SECRET,
      { expiresIn },
    );

    res.cookie(DOCS_SESSION_COOKIE, token, {
      httpOnly: true,
      secure: process.env.NODE_ENV === "production",
      sameSite: "strict",
      ...(maxAge ? { maxAge } : {}),
    });

    res.json({ ok: true });
  } catch (err) {
    console.error("Docs login error:", err);
    res.status(500).json({ error: "Internal server error" });
  }
});

// Docs logout
app.post("/api/docs/logout", (req, res) => {
  res.clearCookie(DOCS_SESSION_COOKIE);
  res.redirect("/api/docs/login");
});

// API Docs - HTML page (protected)
app.get("/api/docs", requireDocsSession, (req, res) => {
  res.sendFile(path.join(__dirname, "views", "api-docs.html"));
});

// API Docs - JSON info for the docs page (protected)
app.get("/api/docs/info", requireDocsSession, (req, res) => {
  res.json({
    status: "OK",
    env: process.env.NODE_ENV || "development",
    uptime: process.uptime(),
    ngrokUrl,
    timestamp: new Date().toISOString(),
  });
});

// Health check endpoint
app.get("/api/health", (req, res) => {
  res.json({ status: "OK", message: "Server is running" });
});

// Test endpoint for Flutter connectivity
app.get("/api/test", (req, res) => {
  console.log("Test endpoint hit from:", req.ip);
  res.json({
    status: "OK",
    message: "Connection successful",
    timestamp: new Date().toISOString(),
    ip: req.ip,
  });
});

// Error handling middleware
const errorHandler = (err, req, res, next) => {
  console.error(err.stack);
  res.status(500).json({
    error: "Something went wrong!",
    message: process.env.NODE_ENV === "development" ? err.message : "Internal server error",
  });
};

app.use(errorHandler);

const PORT = process.env.PORT || 5000;
server.listen(PORT, async () => {
  console.log(`Server running on port ${PORT}`);
  console.log(`Socket.IO enabled for real-time updates`);
  console.log(`API Docs: http://localhost:${PORT}/api/docs`);

  // Finalize shifts whose close was requested before today (runs now and every minute).
  startShiftScheduler();

  // Attendance selfies are deleted after 90 days (runs now and every 6 hours).
  startAttendanceScheduler(pool);

  // Broadcast server-info to docs clients every 10 seconds via Socket.IO
  setInterval(() => {
    io.emit("server-info", {
      status: "OK",
      env: process.env.NODE_ENV || "development",
      uptime: process.uptime(),
      ngrokUrl,
      timestamp: new Date().toISOString(),
    });
  }, 10000);

  // Start ngrok if auth token is provided. A fixed domain (NGROK_DOMAIN, or NGROK_API_URL when it
  // holds one, e.g. "name.ngrok-free.dev") keeps the public URL the same across restarts, so the
  // app doesn't need a new build every time.
  const ngrokDomain = (process.env.NGROK_DOMAIN || process.env.NGROK_API_URL || "")
    .trim()
    .replace(/^https?:\/\//, "")
    .replace(/\/.*$/, "");
  const useDomain = ngrokDomain.includes(".") && !/^(localhost|127\.|10\.)/.test(ngrokDomain);
  if (process.env.NGROK_AUTHTOKEN) {
    try {
      const listener = await ngrok.forward({
        addr: PORT,
        authtoken: process.env.NGROK_AUTHTOKEN,
        ...(useDomain ? { domain: ngrokDomain } : {}),
      });
      ngrokUrl = listener.url();
      console.log(`\nngrok public URL : ${ngrokUrl}`);
      console.log(`API Docs           : ${ngrokUrl}/api/docs\n`);

      // Auto-write ngrok URL to app/.env so Flutter picks it up
      const fs = require("fs");
      const timeout = process.env.API_TIMEOUT || 30000;
      fs.writeFileSync("./app/.env", `API_BASE_URL=${ngrokUrl}\nAPI_TIMEOUT=${timeout}`);
      console.log("✅ app/.env updated with ngrok URL");
    } catch (err) {
      console.warn("⚠️  ngrok failed to start:", err.message);
    }
  } else {
    console.warn("⚠️  NGROK_AUTHTOKEN not set — skipping ngrok tunnel");
    // Write emulator localhost alias so Flutter still works
    const fs = require("fs");
    const timeout = process.env.API_TIMEOUT || 30000;
    fs.writeFileSync("./app/.env", `API_BASE_URL=http://10.0.2.2:${PORT}\nAPI_TIMEOUT=${timeout}`);
    console.log(`✅ app/.env updated with emulator URL: http://10.0.2.2:${PORT}`);
  }
});
