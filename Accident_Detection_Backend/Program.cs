using Microsoft.AspNetCore.HttpOverrides;
using Microsoft.EntityFrameworkCore;
using MySqlConnector;
using Accident_Detection_Backend.Models;
using Accident_Detection_Backend.Services;

var builder = WebApplication.CreateBuilder(args);

// Bind to Render / cloud PORT environment variable when provided (e.g., PORT=10000).
// Locally (when PORT is unset), launchSettings.json (http://0.0.0.0:5192) is used unchanged.
var port = Environment.GetEnvironmentVariable("PORT");
if (!string.IsNullOrWhiteSpace(port))
{
    builder.WebHost.UseUrls($"http://0.0.0.0:{port}");
}

// Add services to the container.
builder.Services.AddControllers();
builder.Services.AddEndpointsApiExplorer();
builder.Services.AddSwaggerGen();

// Trust reverse-proxy headers from Render / cloud load balancers
builder.Services.Configure<ForwardedHeadersOptions>(options =>
{
    options.ForwardedHeaders = ForwardedHeaders.XForwardedFor | ForwardedHeaders.XForwardedProto;
    options.KnownIPNetworks.Clear();
    options.KnownProxies.Clear();
});

// Add CORS so iOS app and any frontend can reach the API
builder.Services.AddCors(options =>
{
    options.AddPolicy("AllowAll", policy =>
    {
        policy.AllowAnyOrigin()
              .AllowAnyMethod()
              .AllowAnyHeader();
    });
});

// Register push notification service for APNS / Firebase emergency alerts
builder.Services.AddHttpClient<PushNotificationService>();

// Register Dynamic Vehicle Crash Scaling Factors & Physical Constants
var scalingConfig = builder.Configuration.GetSection("CrashScalingConfig").Get<Accident_Detection_Backend.Services.ScalingFactors>()
                    ?? builder.Configuration.GetSection("CrashScaling").Get<Accident_Detection_Backend.Services.ScalingFactors>()
                    ?? new Accident_Detection_Backend.Services.ScalingFactors();

builder.Services.AddSingleton(scalingConfig);

// Resolve MySQL connection string:
// 1. DATABASE_URL env var (supports Aiven's Service URI directly: mysql://user:pass@host:port/db?ssl-mode=REQUIRED)
// 2. ConnectionStrings:DefaultConnection (Render env var ConnectionStrings__DefaultConnection or local appsettings.json)
var rawConnectionString = Environment.GetEnvironmentVariable("DATABASE_URL");
if (string.IsNullOrWhiteSpace(rawConnectionString))
{
    rawConnectionString = builder.Configuration.GetConnectionString("DefaultConnection");
}

if (string.IsNullOrWhiteSpace(rawConnectionString))
{
    throw new InvalidOperationException("No MySQL connection string configured. Set DATABASE_URL or ConnectionStrings__DefaultConnection.");
}

var connectionString = NormalizeMySqlConnectionString(rawConnectionString);

ServerVersion serverVersion;
try
{
    serverVersion = ServerVersion.AutoDetect(connectionString);
}
catch (Exception ex)
{
    Console.WriteLine($"[Startup] ServerVersion.AutoDetect failed ({ex.Message}). Falling back to MySQL 8.0.36.");
    serverVersion = new MySqlServerVersion(new Version(8, 0, 36));
}

builder.Services.AddDbContext<AppDbContext>(options =>
    options.UseMySql(
        connectionString,
        serverVersion,
        mySqlOptions => mySqlOptions.EnableRetryOnFailure(
            maxRetryCount: 5,
            maxRetryDelay: TimeSpan.FromSeconds(10),
            errorNumbersToAdd: null)));

var app = builder.Build();

app.UseForwardedHeaders();

// Enable Swagger in Development or when ENABLE_SWAGGER=true
var enableSwagger = app.Environment.IsDevelopment() ||
                    string.Equals(Environment.GetEnvironmentVariable("ENABLE_SWAGGER"), "true", StringComparison.OrdinalIgnoreCase);
if (enableSwagger)
{
    app.UseSwagger();
    app.UseSwaggerUI();
}

// Render terminates TLS at its edge proxy and forwards HTTP to $PORT inside the container,
// so only redirect HTTPS when running outside a cloud reverse-proxy PORT binding.
if (string.IsNullOrWhiteSpace(port))
{
    app.UseHttpsRedirection();
}

app.UseCors("AllowAll");  // Enable CORS before authorization

app.UseAuthorization();

// Root status & health endpoints (useful for Render health checks and waking up the free tier in Safari)
app.MapGet("/", () => Results.Ok(new
{
    service = "Accident Detection & Alert System API",
    status = "running",
    health = "/health",
    dbHealth = "/health/db",
    utcTime = DateTime.UtcNow
}));

app.MapGet("/health", () => Results.Ok(new
{
    status = "ok",
    environment = app.Environment.EnvironmentName,
    utcTime = DateTime.UtcNow
}));

app.MapGet("/health/db", async (AppDbContext db) =>
{
    try
    {
        var canConnect = await db.Database.CanConnectAsync();
        if (!canConnect)
        {
            return Results.Problem("Cannot connect to MySQL database.", statusCode: 503);
        }

        var users = await db.Users.CountAsync();
        var cars = await db.Cars.CountAsync();
        var rescues = await db.Rescues.CountAsync();
        var accidents = await db.Accidents.CountAsync();

        return Results.Ok(new
        {
            status = "connected",
            counts = new { users, cars, rescues, accidents },
            utcTime = DateTime.UtcNow
        });
    }
    catch (Exception ex)
    {
        return Results.Problem($"Database check failed: {ex.Message}", statusCode: 503);
    }
});

app.MapControllers();

app.Run();

/// <summary>
/// Converts a cloud MySQL URI (such as Aiven's "Service URI": mysql://user:pass@host:port/defaultdb?ssl-mode=REQUIRED)
/// into a standard MySqlConnector connection string. Leaves standard semicolon-separated connection strings unchanged.
/// </summary>
static string NormalizeMySqlConnectionString(string raw)
{
    var trimmed = raw.Trim();
    if (!trimmed.StartsWith("mysql://", StringComparison.OrdinalIgnoreCase) &&
        !trimmed.StartsWith("mysqls://", StringComparison.OrdinalIgnoreCase))
    {
        return trimmed;
    }

    var uri = new Uri(trimmed);
    var userInfo = uri.UserInfo.Split(':', 2);
    var user = userInfo.Length > 0 ? Uri.UnescapeDataString(userInfo[0]) : string.Empty;
    var password = userInfo.Length > 1 ? Uri.UnescapeDataString(userInfo[1]) : string.Empty;
    var database = Uri.UnescapeDataString(uri.AbsolutePath.TrimStart('/'));

    var sslMode = MySqlSslMode.Required;
    if (!string.IsNullOrWhiteSpace(uri.Query))
    {
        var pairs = uri.Query.TrimStart('?').Split('&', StringSplitOptions.RemoveEmptyEntries);
        foreach (var pair in pairs)
        {
            var kv = pair.Split('=', 2);
            if (kv.Length == 2 &&
                (kv[0].Equals("ssl-mode", StringComparison.OrdinalIgnoreCase) ||
                 kv[0].Equals("sslmode", StringComparison.OrdinalIgnoreCase)))
            {
                var mode = Uri.UnescapeDataString(kv[1]).ToUpperInvariant();
                sslMode = mode switch
                {
                    "DISABLED" or "NONE" => MySqlSslMode.None,
                    "PREFERRED" => MySqlSslMode.Preferred,
                    "VERIFY_CA" => MySqlSslMode.VerifyCA,
                    "VERIFY_IDENTITY" or "VERIFY_FULL" => MySqlSslMode.VerifyFull,
                    _ => MySqlSslMode.Required
                };
            }
        }
    }

    var csb = new MySqlConnectionStringBuilder
    {
        Server = uri.Host,
        Port = (uint)(uri.Port > 0 ? uri.Port : 3306),
        Database = database,
        UserID = user,
        Password = password,
        SslMode = sslMode,
        AllowUserVariables = true,
        ConnectionTimeout = 30
    };

    return csb.ConnectionString;
}
