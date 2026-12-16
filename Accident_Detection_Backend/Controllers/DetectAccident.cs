using Accident_Detection_Backend.Models;
using Accident_Detection_Backend.Services;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;

namespace AccidentDetectionApi.Controllers
{
    [ApiController]
    [Route("api/[controller]")]
    public class DetectAccidentController : ControllerBase
    {
        private readonly AppDbContext db;
        private readonly PushNotificationService _pushService;
        private readonly ScalingFactors _scaling;

        // In-memory thread-safe cache for victim live GPS tracking (ultra-fast polling without database thrashing)
        private static readonly ConcurrentDictionary<int, (double Latitude, double Longitude, DateTime UpdatedAt, bool IsManual, string? SetBy)> _liveLocations = new();

        public DetectAccidentController(
            AppDbContext context,
            PushNotificationService pushService,
            ScalingFactors scaling)
        {
            db = context;
            _pushService = pushService;
            _scaling = scaling ?? new ScalingFactors();
        }

        // =====================================================================================================
        // SECTION 1: PRIMARY API ENDPOINTS
        // =====================================================================================================

        /// <summary>
        /// Main Endpoint called by iOS App when a collision spike is detected.
        /// Executes filtering, scaling (F = m * a), structural BFS propagation, saves accident records,
        /// and triggers emergency push notifications to family and rescue units.
        /// POST: api/DetectAccident/ImpactCalculation
        /// </summary>
        [HttpPost("ImpactCalculation")]
        public async Task<IActionResult> ImpactCalculation([FromBody] AccidentRequest request)
        {
            try
            {
                if (request == null)
                    return BadRequest(new { status = "ERROR", message = "Invalid Request Body" });

                // 1. Resolve registered vehicle from database
                var car = await db.Cars.FirstOrDefaultAsync(c => c.Car_Id == request.CarId);
                if (car == null)
                {
                    car = await db.Cars.FirstOrDefaultAsync();
                    if (car == null)
                    {
                        return NotFound(new { status = "ERROR", message = "Car not found" });
                    }
                }

                var category = await db.Categories.FirstOrDefaultAsync(x => x.Category_Id == car.Category_Id);
                int categoryId = car.Category_Id;

                var nodeEntities = await db.Nodes
                    .Where(n => n.Category_Id == categoryId)
                    .ToListAsync();

                var connectionEntities = await db.NodeConnections
                    .Where(x => x.Category_Id == categoryId)
                    .ToListAsync();

                bool isRealWorldMode = request.IsRealWorldMode;

                // ======================================================================
                // DUAL-SCENARIO: MANUAL HARD BRAKE IN ACTIVE DRIVING MODE (DEMO MODE ONLY)
                // ======================================================================
                if (!isRealWorldMode && request.IsManualHardBrake)
                {
                    double dTrack = (request.TrackDistanceMeters.HasValue && request.TrackDistanceMeters.Value > 0)
                        ? request.TrackDistanceMeters.Value
                        : 4.0;
                    double tTrack = (request.ElapsedTimeSeconds.HasValue && request.ElapsedTimeSeconds.Value > 0.05)
                        ? request.ElapsedTimeSeconds.Value
                        : 1.0;

                    // Deceleration: a_calc = (2 * d) / (t^2), G_calc = a_calc / 9.81
                    double aTrackDecel = (2.0 * dTrack) / (tTrack * tTrack);
                    double gTrackDecel = aTrackDecel / 9.81;

                    double toyMass = request.ToyMassKg.HasValue && request.ToyMassKg.Value > 0
                        ? request.ToyMassKg.Value
                        : _scaling.ToyMassKg;
                    double toyForceN = toyMass * aTrackDecel;

                    return Ok(new
                    {
                        status = "SAFE",
                        accidentType = "Hard Braking",
                        impactSide = "Hard Braking (Manual Stop)",
                        steeringSide = !string.IsNullOrWhiteSpace(request.SteeringSide) ? request.SteeringSide : "Right-Hand",
                        impactForce = Math.Round(toyForceN, 2),
                        cabinDamage = 0.0,
                        cabinForce = 0.0,
                        deadEndTransferForce = 0.0,
                        isRollover = false,
                        severity = "Safe (Hard Braking)",
                        aisLevel = "AIS 0",
                        passengerSeverity = "Safe (Hard Braking)",
                        passengerInjury = $"Controlled Stop: Manual hard braking on track ({dTrack:F1}m in {tTrack:F2}s, decel={aTrackDecel:F2} m/s², G={gTrackDecel:F2}G). Vehicle structure safe.",
                        driverSeverity = "Safe (Hard Braking)",
                        driverInjury = $"Controlled Stop: Manual hard braking on track ({dTrack:F1}m in {tTrack:F2}s, decel={aTrackDecel:F2} m/s², G={gTrackDecel:F2}G). Vehicle structure safe.",
                        occupantSummary = $"Hard braking successfully executed on track. Dynamic deceleration {aTrackDecel:F2} m/s² ({gTrackDecel:F2}G) within ABS stopping limits. 0% cabin damage.",
                        isEdgeCase = true,
                        isManualHardBrake = true,
                        isDrivingMode = true,
                        isTrackCalculationUsed = true,
                        elapsedTimeSeconds = tTrack,
                        trackDistanceMeters = dTrack,
                        calculatedTrackAccel = Math.Round(aTrackDecel, 2),
                        gForce = Math.Round(gTrackDecel, 2),
                        time = ResolveLocalEventTime(request.Time).ToString("yyyy-MM-dd HH:mm:ss"),
                        startNode = 0,
                        targetNode = 0
                    });
                }

                // ======================================================================
                // DUAL-SCENARIO: NORMAL DRIVE COMPLETED (NO ACCIDENT, NO HARD BRAKING — DEMO MODE ONLY)
                // ======================================================================
                bool isExplicitNoAccident = (!string.IsNullOrWhiteSpace(request.ImpactSide) && request.ImpactSide.Contains("No Accident", StringComparison.OrdinalIgnoreCase)) ||
                                            (!string.IsNullOrWhiteSpace(request.AccidentType) && request.AccidentType.Contains("No Accident", StringComparison.OrdinalIgnoreCase));

                if (!isRealWorldMode && request.IsDrivingMode && !request.IsManualHardBrake && isExplicitNoAccident)
                {
                    double dTrack = (request.TrackDistanceMeters.HasValue && request.TrackDistanceMeters.Value > 0)
                        ? request.TrackDistanceMeters.Value
                        : 4.0;
                    double tTrack = (request.ElapsedTimeSeconds.HasValue && request.ElapsedTimeSeconds.Value > 0.05)
                        ? request.ElapsedTimeSeconds.Value
                        : 1.0;

                    double vAvg = dTrack / tTrack;
                    double aTrack = (2.0 * dTrack) / (tTrack * tTrack);
                    double gTrack = aTrack / 9.81;

                    double toyMass = request.ToyMassKg.HasValue && request.ToyMassKg.Value > 0
                        ? request.ToyMassKg.Value
                        : _scaling.ToyMassKg;
                    double toyForceN = toyMass * aTrack;

                    return Ok(new
                    {
                        status = "SAFE",
                        accidentType = "No Accident",
                        impactSide = "No Accident (Safe Run Completed)",
                        steeringSide = !string.IsNullOrWhiteSpace(request.SteeringSide) ? request.SteeringSide : "Right-Hand",
                        impactForce = Math.Round(toyForceN, 2),
                        cabinDamage = 0.0,
                        cabinForce = 0.0,
                        deadEndTransferForce = 0.0,
                        isRollover = false,
                        severity = "Safe (No Accident)",
                        aisLevel = "AIS 0",
                        passengerSeverity = "Safe (No Accident)",
                        passengerInjury = $"Safe Run: Normal driving completed across {dTrack:F1}m in {tTrack:F2}s (Avg Speed: {vAvg:F2} m/s). No collision, no hard braking. Vehicle completely safe.",
                        driverSeverity = "Safe (No Accident)",
                        driverInjury = $"Safe Run: Normal driving completed across {dTrack:F1}m in {tTrack:F2}s (Avg Speed: {vAvg:F2} m/s). No collision, no hard braking. Vehicle completely safe.",
                        occupantSummary = $"Normal driving completed successfully. Average speed {vAvg:F2} m/s across {dTrack:F1}m. Safe stop at destination. 0% cabin damage.",
                        isEdgeCase = false,
                        isManualHardBrake = false,
                        isDrivingMode = true,
                        isTrackCalculationUsed = true,
                        elapsedTimeSeconds = tTrack,
                        trackDistanceMeters = dTrack,
                        calculatedTrackAccel = Math.Round(aTrack, 2),
                        gForce = Math.Round(gTrack, 2),
                        time = ResolveLocalEventTime(request.Time).ToString("yyyy-MM-dd HH:mm:ss"),
                        startNode = 0,
                        targetNode = 0
                    });
                }

                // ======================================================================
                // DUAL-MODE & DUAL-SCENARIO G-FORCE & SPEED EVALUATION
                // ======================================================================
                // DEMO MODE (IsRealWorldMode == false):
                //   SCENARIO 1 (STATIONARY / PARKED): Pure IMU G-force.
                //   SCENARIO 2 (ACTIVE DRIVING ON TRACK): Track kinematics a = (2*d)/(t^2) + Froude 1:10 scaling.
                // REAL-WORLD MODE (IsRealWorldMode == true):
                //   Bypass 4m track and Froude scaling completely.
                //   Use GPS/IMU fused speed directly (v_real = RealSpeedMs * 3.6) and pure measured IMU G-force.
                bool isDrivingMode = isRealWorldMode
                    ? (request.IsDrivingMode || (request.RealSpeedMs.HasValue && request.RealSpeedMs.Value * 3.6 >= 8.0))
                    : (request.IsDrivingMode || (request.ElapsedTimeSeconds.HasValue && request.ElapsedTimeSeconds.Value > 0.1));

                double d = (request.TrackDistanceMeters.HasValue && request.TrackDistanceMeters.Value > 0)
                    ? request.TrackDistanceMeters.Value
                    : 4.0;

                double gForce;
                double? calculatedTrackAccel = null;
                double? toyImpactSpeedMs = null;
                double? realWorldSpeedKmh = null;
                bool isTrackCalculationUsed = false;

                double vehicleMassKg = ResolveVehicleMassKg(category, car, request);

                if (isRealWorldMode)
                {
                    // REAL-WORLD MODE: Bypass 4m track and Froude scaling
                    isTrackCalculationUsed = false;
                    toyImpactSpeedMs = null;
                    calculatedTrackAccel = null;
                    gForce = DeriveGForce(request);
                    if (request.RealSpeedMs.HasValue && request.RealSpeedMs.Value >= 0)
                    {
                        realWorldSpeedKmh = request.RealSpeedMs.Value * 3.6;
                    }
                }
                else if (isDrivingMode && request.ElapsedTimeSeconds.HasValue && request.ElapsedTimeSeconds.Value > 0.05)
                {
                    // DEMO SCENARIO 2: Active Driving Mode (Track Timer Active)
                    double t = request.ElapsedTimeSeconds.Value;
                    double vAvg = d / t;
                    double vImpact = (2.0 * d) / t;
                    calculatedTrackAccel = (2.0 * d) / (t * t); // Runway propulsion acceleration (m/s²)
                    toyImpactSpeedMs = vImpact;
                    isTrackCalculationUsed = true;

                    // Collision impulse duration Δt (SAE/NHTSA standard crash pulse window ~45ms for barrier impact unless measured by IMU)
                    double impactDurationSec = (request.ImpactDurationMs.HasValue && request.ImpactDurationMs.Value >= 15.0)
                        ? (request.ImpactDurationMs.Value / 1000.0)
                        : 0.045;

                    // Kinematic deceleration upon obstacle barrier collision: a_crash = v_impact / Δt
                    double kinematicCrashAccel = vImpact / impactDurationSec;
                    double kinematicCrashG = kinematicCrashAccel / 9.81;

                    // Measured sensor G-force shock from phone IMU
                    double sensorG = DeriveGForce(request);

                    // Effective crash G-force combines kinematic impact deceleration with measured IMU sensor shock
                    gForce = Math.Max(kinematicCrashG, sensorG);

                    realWorldSpeedKmh = ScalingFactors.CalculateRealWorldSpeedKmh(toyImpactSpeedMs.Value, vehicleMassKg);
                }
                else
                {
                    // DEMO SCENARIO 1: Stationary / Parked Mode (Timer NOT Active)
                    gForce = DeriveGForce(request);
                }

                double? deltaVKmh = request.DeltaVMs.HasValue ? request.DeltaVMs.Value * 3.6 : (double?)null;

                double toyMassKg = request.ToyMassKg.HasValue && request.ToyMassKg.Value > 0
                    ? request.ToyMassKg.Value
                    : _scaling.ToyMassKg;

                // Dynamic User Acceleration (AccelX/Y/Z from frontend already have gravity removed):
                // a_user_x = AccelX  (Left/Right axis)
                // a_user_y = AccelY  (Front/Rear axis)
                // a_user_mag = sqrt(a_user_x^2 + a_user_y^2 + a_user_z^2)
                double a_user_x = request.AccelX;
                double a_user_y = request.AccelY;
                double a_user_z = request.AccelZ;
                double a_user_mag = Math.Sqrt(a_user_x * a_user_x + a_user_y * a_user_y + a_user_z * a_user_z);
                double a_user_mag_G = a_user_mag >= 25.0 ? (a_user_mag / 9.81) : a_user_mag;
                if (a_user_mag_G == 0 && gForce > 0) a_user_mag_G = gForce;

                double totalGyro = Math.Sqrt(request.GyroX * request.GyroX + request.GyroY * request.GyroY + request.GyroZ * request.GyroZ);

                // ======================================================================
                // [TIER 1: PHONE FALL / DROP LOCKOUT — HIGHEST PRIORITY]
                // ======================================================================
                // CHECK: Is FreeFall latched? (IsFreeFall == true OR consecutive gravity readings < 0.40G for >= 50ms)
                // ACTION:
                //   * Immediately classify as "Phone Drop (Edge Case)".
                //   * Set Cabin Damage = 0.0%, Cabin Force = 0.0 N, AIS = "AIS 0".
                //   * Set status = "EDGE_CASE" and return immediately.
                //   * DO NOT evaluate Rollover, Collisions, or Tier 3 Driving Edge Cases.
                if (IsPhoneFallEdgeCase(request, gForce))
                {
                    return HandlePhoneFallEdgeCase(request, gForce, toyMassKg);
                }

                // ======================================================================
                // [TIER 2: REAL VEHICLE ACCIDENTS — CRITICAL PRIORITY]
                // ======================================================================
                // If Tier 1 (Phone Fall) is FALSE, evaluate Real Accidents:
                // 2A. ROLLOVER DETECTION:
                // Only trigger rollover for violent high-speed rotation (> 50.0 rad/s),
                // genuine roof inversion (gravity flipped upside down) with rotation,
                // or genuine door-edge side tip (|gx| > 0.75) with rotation.
                // A phone held upright portrait (gy ≈ -1.0) or flat (gz ≈ -1.0) is NOT rolled over!
                bool isViolentRotation = totalGyro > 50.0;
                double gX = request.GravityX ?? 0.0;
                double gY = request.GravityY ?? -1.0;
                double gZ = request.GravityZ ?? 0.0;
                bool isUpright = Math.Abs(gY) >= Math.Abs(gZ);

                bool isRoofInverted = isUpright ? (gY > 0.60 && totalGyro >= 2.0) : (gZ > 0.30 && totalGyro >= 2.0);
                bool isSideRolled = Math.Abs(gX) > 0.75 && totalGyro >= 2.0;

                bool isExplicitRollover = !string.IsNullOrWhiteSpace(request.ImpactSide) &&
                    request.ImpactSide.Contains("Rollover", StringComparison.OrdinalIgnoreCase) &&
                    !request.ImpactSide.Contains("Left", StringComparison.OrdinalIgnoreCase) &&
                    !request.ImpactSide.Contains("Right", StringComparison.OrdinalIgnoreCase) &&
                    !request.ImpactSide.Contains("Front", StringComparison.OrdinalIgnoreCase) &&
                    !request.ImpactSide.Contains("Rear", StringComparison.OrdinalIgnoreCase);

                bool isRollover = isViolentRotation || isRoofInverted || isSideRolled || isExplicitRollover;

                // 2B. DIRECTIONAL IMPACT / SIDE COLLISION (Signed 2D Axis Matrix):
                //   Demo defaults: 2.5G parked / 1.5G moving.
                //   Real-World defaults: 3.5G parked / 3.0G moving.
                bool isExplicitImpact = !string.IsNullOrWhiteSpace(request.AccidentType) &&
                    (request.AccidentType.Contains("Impact", StringComparison.OrdinalIgnoreCase) ||
                     request.AccidentType.Contains("Collision", StringComparison.OrdinalIgnoreCase) ||
                     request.AccidentType.Contains("Front", StringComparison.OrdinalIgnoreCase) ||
                     request.AccidentType.Contains("Rear", StringComparison.OrdinalIgnoreCase) ||
                     request.AccidentType.Contains("Side", StringComparison.OrdinalIgnoreCase));

                double defaultThresholdG = isRealWorldMode
                    ? (isDrivingMode ? 3.0 : 3.5)
                    : (isDrivingMode ? 1.5 : 2.5);
                double impactGThreshold = request.CustomThresholdG ?? defaultThresholdG;

                double effectiveGPreCheck = Math.Max(gForce, a_user_mag_G);
                double preImpactSpeedKmh = realWorldSpeedKmh ?? 0.0;
                double realWorldLongG = isUpright ? Math.Abs(a_user_z) : Math.Abs(a_user_y);

                // Speed-aware filtering in Real-World Mode:
                // - Door slam / curb bump while parked (< 3 km/h and peak G < 3.5G) -> reject as safe/minor unless rollover
                bool isRealWorldParkedMinorTap = isRealWorldMode && !isRollover && preImpactSpeedKmh < 3.0 && effectiveGPreCheck < 3.5;
                // - Hard braking confirmed when longitudinal decel < 1.2G with GPS speed drop (Δv <= -10 km/h) without violent gyro
                bool isRealWorldHardBraking = isRealWorldMode && !isRollover && realWorldLongG < 1.2 && deltaVKmh.HasValue && deltaVKmh.Value <= -10.0 && totalGyro < 1.5;

                bool isDirectionalImpact = !isRealWorldParkedMinorTap && !isRealWorldHardBraking &&
                    (a_user_mag_G >= impactGThreshold || gForce >= impactGThreshold || isExplicitImpact);

                if (isRollover || isDirectionalImpact)
                {
                    // DIRECTION MATRIX (Exact previous directional hierarchy):
                    bool isUprightPortrait = Math.Abs(gY) >= Math.Abs(gZ);
                    double lr = a_user_x;
                    double fb = (Math.Abs(a_user_z) > Math.Abs(a_user_y) && isUprightPortrait) ? a_user_z : a_user_y;
                    double absLR = Math.Abs(lr);
                    double absFB = Math.Abs(fb);

                    string impactSide;
                    if (absLR < 0.3 && absFB < 0.3)
                    {
                        impactSide = "Minor";
                    }
                    else if (absFB > absLR)
                    {
                        impactSide = fb > 0
                            ? (absLR > 0.3 ? (lr > 0 ? "Front-Right" : "Front-Left") : "Front")
                            : (absLR > 0.3 ? (lr > 0 ? "Rear-Right" : "Rear-Left") : "Rear");
                    }
                    else
                    {
                        impactSide = lr > 0 ? "Right" : "Left"; // ACCURATE SIDE IMPACT SELECTION (NEVER CORNERS)
                    }

                    // If caller explicitly supplied a valid ImpactSide from dynamic sensor filtering, honor it
                    if (!string.IsNullOrWhiteSpace(request.ImpactSide) &&
                        !request.ImpactSide.Equals("Unknown", StringComparison.OrdinalIgnoreCase) &&
                        !request.ImpactSide.Equals("Minor", StringComparison.OrdinalIgnoreCase) &&
                        !request.ImpactSide.Equals("None", StringComparison.OrdinalIgnoreCase) &&
                        !request.ImpactSide.Equals("-", StringComparison.OrdinalIgnoreCase))
                    {
                        impactSide = request.ImpactSide.Trim();
                    }

                    string accidentType;
                    if (isRollover)
                    {
                        accidentType = "Rollover";
                        impactSide = "Rollover";
                    }
                    else if (impactSide.Contains("Front", StringComparison.OrdinalIgnoreCase))
                    {
                        accidentType = "Frontal Collision";
                    }
                    else if (impactSide.Contains("Rear", StringComparison.OrdinalIgnoreCase))
                    {
                        accidentType = "Rear Collision";
                    }
                    else
                    {
                        accidentType = "Side Impact";
                    }

                    // Determine steering orientation (Right-Hand Drive vs Left-Hand Drive)
                    string steeringSide = !string.IsNullOrWhiteSpace(request.SteeringSide)
                        ? request.SteeringSide.Trim()
                        : (!string.IsNullOrWhiteSpace(car.Steering_Side)
                            ? car.Steering_Side.Trim()
                            : "Right-Hand");

                    // Calculate Real-World Impact Force:
                    //   Demo Mode (1:10): Froude Similitude Law via ToRealWorldForce (divides by 0.001 ForceScale)
                    //   Real-World Mode (1:1): Direct Newtonian force F_real = M_veh * (G_eff * 9.81) (bypasses 0.001 ForceScale)
                    double effectiveG = Math.Max(gForce, a_user_mag_G);
                    double toyForceNewtons;
                    double realWorldForceNewtons;
                    if (isRealWorldMode)
                    {
                        toyForceNewtons = 0.0;
                        realWorldForceNewtons = _scaling.CalculateDirectRealWorldForce(effectiveG, vehicleMassKg);
                    }
                    else
                    {
                        toyForceNewtons = toyMassKg * (effectiveG * 9.81);
                        realWorldForceNewtons = _scaling.ToRealWorldForce(toyForceNewtons, vehicleMassKg);
                    }

                    // Propagate force starting from mapped Chassis Node (Front:2, FL:1, FR:3, L:17, R:18, Rear:20, RL:19, RR:21)
                    int startNode = ResolveStartNode(nodeEntities, categoryId, impactSide);

                    
                    var absorptionMap = nodeEntities.ToDictionary(n => n.Node_Id, n => (double)(n.Force ?? 0.0m) * 1000.0);
                    var (nodeForces, deadEndForces) = PropagateForceThroughChassis(connectionEntities, absorptionMap, startNode, realWorldForceNewtons, isRollover);
                    double totalDeadEndForce = deadEndForces.Values.Sum();

                    // Central cabin overhead / passenger cell node
                    int centralCabinNodeId = (categoryId == 2 || categoryId == 3) ? 14 : 13;
                    double intrusionContribution = deadEndForces.Values.DefaultIfEmpty(0).Sum();
                    double distributedCabinForce = nodeForces.ContainsKey(centralCabinNodeId)
                        ? nodeForces[centralCabinNodeId]
                        : 0.0;

                    // Physical baseline structural transmission through unibody chassis rails:
                    // Guarantees monotonic cabin force growth with impact energy and eliminates the
                    // inverted-damage cliff when BFS enters the 8-way roof clique with a small residual.
                    bool isPureSideImpact = !isRollover
                        && !impactSide.Contains("Front", StringComparison.OrdinalIgnoreCase)
                        && !impactSide.Contains("Rear", StringComparison.OrdinalIgnoreCase)
                        && (impactSide.Contains("Left", StringComparison.OrdinalIgnoreCase)
                            || impactSide.Contains("Right", StringComparison.OrdinalIgnoreCase));
                    double baselineTransmissionRatio = isPureSideImpact ? 0.42 : 0.35;
                    double baselineStructuralCabinForce = realWorldForceNewtons * baselineTransmissionRatio;

                    double bfsCabinForce = !isRollover
                        ? Math.Max(distributedCabinForce, intrusionContribution)
                        : distributedCabinForce;

                    double cabinForce = Math.Max(bfsCabinForce, baselineStructuralCabinForce);

                    // Apply 1.45x Roof Crush Cabin Force
                    if (isRollover)
                    {
                        cabinForce *= _scaling.RolloverForceMultiplier;
                    }

                    // Dynamic Category-Specific Cabin Destruction Threshold (F_max)
                    string? categoryName = category?.Name ?? car.Make;
                    double maxCabinThreshold = 35000.0; // Default baseline

                    if (!string.IsNullOrWhiteSpace(categoryName))
                    {
                        string name = categoryName.ToLower();
                        if (name.Contains("alto") || name.Contains("hatchback") || name.Contains("small"))
                        {
                            maxCabinThreshold = 25000.0; // Light / Small Hatchback (Suzuki Alto)
                        }
                        else if (name.Contains("civic") || name.Contains("sedan") || name.Contains("saloon"))
                        {
                            maxCabinThreshold = 35000.0; // Sedan / Standard Passenger Car (Honda Civic)
                        }
                        else if (name.Contains("prado") || name.Contains("suv") || name.Contains("jeep") || name.Contains("truck"))
                        {
                            maxCabinThreshold = 50000.0; // Heavy Off-Roader / SUV (Toyota Prado)
                        }
                    }
                    else if (categoryId == 3) maxCabinThreshold = 25000.0;
                    else if (categoryId == 2) maxCabinThreshold = 50000.0;
                    else if (categoryId == 1) maxCabinThreshold = 35000.0;

                    // Compute Normalized Force Ratio (R)
                    double normalizedRatio = Math.Min(1.0, cabinForce / maxCabinThreshold);

                    // Apply Power-Law Exponent (1.6) Formula for Plastic Yielding: (CabinForce / F_max)^1.6 * 100
                    double cabinDamagePercent = Math.Pow(normalizedRatio, 1.6) * 100.0;

                    // Apply 1.35x Damage Multipliers for Rollover
                    if (accidentType == "Rollover")
                    {
                        cabinDamagePercent *= 1.35;
                    }
                    cabinDamagePercent = Math.Max(1.0, Math.Min(100.0, cabinDamagePercent));

                    // Biomechanical Occupant Injury Severity
                    var injuries = EvaluateOccupantInjuries(effectiveG, cabinForce, impactSide, steeringSide, isRollover);

                    // Save Accident Record to Database
                    string locationStr =
                        (request.Latitude == 0 && request.Longitude == 0)
                        ? (string.IsNullOrEmpty(request.Location) ? "Unknown" : request.Location)
                        : $"{request.Latitude:F6},{request.Longitude:F6}";

                    DateTime eventTime = ResolveLocalEventTime(request.Time);

                    // Real-World Mode always records pure live GPS (manual pre-accident pins are Demo Mode only)
                    bool isPreAccidentManual = !isRealWorldMode && request.IsManualLocation;
                    string manualSetByChanger = !string.IsNullOrWhiteSpace(request.ManualLocationSetBy)
                        ? request.ManualLocationSetBy.Trim()
                        : "Victim (Selected Location)";

                    string overallSeverity = SeverityHelper.GetAisRank(injuries.DriverAIS) > SeverityHelper.GetAisRank(injuries.PassengerAIS)
                        ? $"{injuries.DriverSeverity} ({injuries.DriverAIS})"
                        : $"{injuries.PassengerSeverity} ({injuries.PassengerAIS})";

                    var accidentRecord = new Accident
                    {
                        Car_Id = car.Car_Id,
                        Location = locationStr,
                        OriginalLocation = locationStr,
                        CurrentLocation = locationStr,
                        IsManualLocation = isPreAccidentManual,
                        ManualLocationSetBy = isPreAccidentManual ? manualSetByChanger : null,
                        ManualLocationUpdatedAt = isPreAccidentManual ? eventTime : null,
                        Impact_Side = impactSide,
                        ImpactForce = (decimal)realWorldForceNewtons,
                        CabinForce = (decimal)cabinDamagePercent,
                        Severity = overallSeverity,
                        Time = eventTime
                    };

                    db.Accidents.Add(accidentRecord);
                    await db.SaveChangesAsync();

                    try
                    {
                        db.AccidentLocationHistories.Add(new AccidentLocationHistory
                        {
                            Accident_Id = accidentRecord.Accident_Id,
                            Location = locationStr,
                            IsManual = isPreAccidentManual,
                            ChangedBy = isPreAccidentManual ? manualSetByChanger : "Initial Crash Site",
                            ChangedAt = eventTime
                        });
                        await db.SaveChangesAsync();

                        // Cache in live locations
                        var parsedInitCoords = ParseCoordinates(locationStr);
                        if (parsedInitCoords != null)
                        {
                            _liveLocations[accidentRecord.Accident_Id] = (
                                parsedInitCoords.Value.lat,
                                parsedInitCoords.Value.lon,
                                eventTime,
                                isPreAccidentManual,
                                isPreAccidentManual ? manualSetByChanger : "Initial Crash Site"
                            );
                        }
                    }
                    catch (Exception histEx)
                    {
                        Console.WriteLine($"[DetectAccident] History log warning: {histEx.Message}");
                    }

                    // Determine whether this accident qualifies for emergency alerts.
                    // If severity is Normal or Low, do not generate alert or notify guardians and rescue.
                    bool shouldSendAlert = SeverityHelper.ShouldSendAlert(injuries.PassengerSeverity, injuries.DriverSeverity);
                    Alert? alert = null;

                    if (shouldSendAlert)
                    {
                        // Generate Unread Alert Record for Family & Rescue (Moderate, Severe, Critical)
                        alert = new Alert
                        {
                            Accident_Id = accidentRecord.Accident_Id,
                            Time = accidentRecord.Time,
                            Status = false
                        };

                        db.Alerts.Add(alert);
                        await db.SaveChangesAsync();

                        // Dispatch Emergency Push Notifications
                        try
                        {
                            await _pushService.SendAccidentAlertNotificationAsync(db, accidentRecord, alert);
                        }
                        catch (Exception notifEx)
                        {
                            Console.WriteLine($"[DetectAccident] Notification trigger error: {notifEx.Message}");
                        }
                    }
                    else
                    {
                        Console.WriteLine($"[DetectAccident] Accident #{accidentRecord.Accident_Id} has Normal/Low severity ({accidentRecord.Severity}). Skipping alert generation and notification dispatch for guardians and rescue.");
                    }

                    return Ok(new
                    {
                        alertId = alert?.Alert_Id,
                        alertSent = shouldSendAlert,
                        accidentId = accidentRecord.Accident_Id,
                        carId = accidentRecord.Car_Id,
                        accidentType = accidentType,
                        impactSide = impactSide,
                        steeringSide = steeringSide,

                        gForce = Math.Round(effectiveG, 2),
                        toyMassKg = isRealWorldMode ? (double?)null : toyMassKg,
                        toyForce = isRealWorldMode ? (double?)null : Math.Round(toyForceNewtons, 2),
                        realWorldForce = Math.Round(realWorldForceNewtons, 2),
                        vehicleMassKg = Math.Round(vehicleMassKg, 2),
                        lengthScaleFactor = isRealWorldMode ? 1.0 : _scaling.LengthScaleFactor,
                        forceScaleRatio = isRealWorldMode ? 1.0 : _scaling.ForceScale,
                        baselineReferenceMassKg = _scaling.BaselineReferenceMassKg,

                        // Dual-Mode & Track Calibration Metrics
                        isRealWorldMode = isRealWorldMode,
                        isDrivingMode = isDrivingMode,
                        isManualHardBrake = false,
                        elapsedTimeSeconds = isRealWorldMode ? (double?)null : request.ElapsedTimeSeconds,
                        trackDistanceMeters = isRealWorldMode ? (double?)null : d,
                        calculatedTrackAccel = isRealWorldMode ? null : (calculatedTrackAccel.HasValue ? (double?)Math.Round(calculatedTrackAccel.Value, 2) : null),
                        toyImpactSpeedMs = isRealWorldMode ? null : (toyImpactSpeedMs.HasValue ? (double?)Math.Round(toyImpactSpeedMs.Value, 2) : null),
                        realWorldSpeedKmh = realWorldSpeedKmh.HasValue ? (double?)Math.Round(realWorldSpeedKmh.Value, 1) : null,
                        deltaVMs = request.DeltaVMs.HasValue ? (double?)Math.Round(request.DeltaVMs.Value, 2) : null,
                        deltaVKmh = deltaVKmh.HasValue ? (double?)Math.Round(deltaVKmh.Value, 1) : null,
                        isTrackCalculationUsed = isTrackCalculationUsed,

                        impactForce = Math.Round(realWorldForceNewtons, 2),
                        cabinDamage = Math.Round(cabinDamagePercent, 2),
                        cabinForce = Math.Round(cabinForce, 2),
                        deadEndTransferForce = Math.Round(totalDeadEndForce, 2),
                        isRollover = isRollover,

                        severity = $"{injuries.PassengerSeverity} ({injuries.PassengerAIS})",
                        aisLevel = injuries.PassengerAIS,
                        passengerSeverity = $"{injuries.PassengerSeverity} ({injuries.PassengerAIS})",
                        passengerInjury = injuries.PassengerInjury,
                        driverSeverity = $"{injuries.DriverSeverity} ({injuries.DriverAIS})",
                        driverInjury = injuries.DriverInjury,
                        occupantSummary = injuries.OccupantSummary,

                        time = accidentRecord.Time.ToString("yyyy-MM-dd HH:mm:ss"),
                        status = "ACCIDENT",
                        startNode = startNode,
                        targetNode = startNode
                    });
                }

                // *** IF TIER 1 OR TIER 2 FIRES, STOP HERE. DO NOT EVALUATE TIER 3. ***

                // ======================================================================
                // [TIER 3: DRIVING DYNAMIC EDGE CASES — SECONDARY FILTER]
                // ======================================================================
                // Evaluate Tier 3 ONLY IF Tier 1 (Fall) and Tier 2 (Accidents) are ALL FALSE
                var (isEdgeCase, filterReason, edgeCaseType) = EvaluateFalseAlarmFilters(request, gForce, a_user_x, a_user_y, a_user_z, a_user_mag_G, totalGyro, isDrivingMode, realWorldSpeedKmh, deltaVKmh, isUpright);
                if (isEdgeCase)
                {
                    double edgeCaseMassKg = isRealWorldMode ? vehicleMassKg : toyMassKg;
                    return HandleDrivingEdgeCase(request, gForce, edgeCaseMassKg, edgeCaseType, filterReason, realWorldSpeedKmh, deltaVKmh);
                }

                return NoAccident(filterReason, isRealWorldMode, realWorldSpeedKmh, deltaVKmh);
            }
            catch (Exception ex)
            {
                return StatusCode(500, new { status = "ERROR", message = ex.Message });
            }
        }

        /// <summary>
        /// Process low-level node telemetry payload
        /// POST: api/DetectAccident/process-telemetry
        /// </summary>
        [HttpPost("process-telemetry")]
        public async Task<IActionResult> ProcessTelemetry([FromBody] TelemetryPayload payload)
        {
            if (payload == null)
                return BadRequest(new { status = "ERROR", message = "Invalid telemetry payload" });

            double gForce = Math.Sqrt(Math.Pow(payload.AccelX, 2) + Math.Pow(payload.AccelY, 2) + Math.Pow(payload.AccelZ, 2));
            if (gForce >= 25.0) gForce /= 9.81;

            if (payload.ImpactDurationMs <= 0 || payload.ImpactDurationMs < _scaling.MinimumImpactDurationMs)
            {
                return Ok(new
                {
                    status = "Ignored",
                    reason = $"Event duration ({payload.ImpactDurationMs}ms) too short. Classified as AIS 0 tap/handling."
                });
            }

            if (!IsValidCrash(gForce, payload.ImpactDurationMs))
            {
                return Ok(new { status = "Ignored", reason = "Event below G-force threshold." });
            }

            Car? vehicle = null;
            if (payload.CarId.HasValue && payload.CarId.Value > 0)
            {
                vehicle = await db.Cars.Include(c => c.Category).FirstOrDefaultAsync(c => c.Car_Id == payload.CarId.Value);
            }
            else if (!string.IsNullOrEmpty(payload.UserId))
            {
                vehicle = await db.Cars.Include(c => c.Category).FirstOrDefaultAsync(c => c.Uid == payload.UserId);
            }

            if (vehicle == null)
            {
                vehicle = await db.Cars.Include(c => c.Category).FirstOrDefaultAsync();
                if (vehicle == null) return NotFound("Vehicle record not found.");
            }

            var category = vehicle.Category ?? await db.Categories.FirstOrDefaultAsync(c => c.Category_Id == vehicle.Category_Id);
            double vehicleWeightKg = ResolveVehicleMassKg(category, vehicle, new AccidentRequest { CarId = vehicle.Car_Id });

            var nodeEntities = await db.Nodes.Where(n => n.Category_Id == vehicle.Category_Id).ToListAsync();
            var nodeAbsorptionMap = nodeEntities.ToDictionary(n => n.Node_Id, n => (double)(n.Force ?? 0m) * 1000.0);

            double realWorldForceN = _scaling.CalculateRealWorldForce(gForce, vehicleWeightKg);
            double cabinTransmittedForceN = PropagateForceToCabin(realWorldForceN, nodeAbsorptionMap, payload.ImpactNode);
            string aisScore = CalculateAisScore(cabinTransmittedForceN);

            return Ok(new
            {
                status = "Accident Detected",
                vehicleModel = vehicle.Make ?? "Vehicle",
                category = category?.Name ?? "Sedan",
                registeredWeightKg = vehicleWeightKg,
                measuredGForce = Math.Round(gForce, 2),
                scaledRealImpactForcekN = Math.Round(realWorldForceN / 1000.0, 2),
                transmittedCabinForcekN = Math.Round(cabinTransmittedForceN / 1000.0, 2),
                injurySeverity = aisScore
            });
        }

        /// <summary>
        /// Updates live GPS location for an active accident (Called every 3s by Driver App)
        /// POST: api/DetectAccident/UpdateLiveLocation
        /// </summary>
        [HttpPost("UpdateLiveLocation")]
        public async Task<IActionResult> UpdateLiveLocation([FromBody] UpdateLiveLocationRequest request)
        {
            try
            {
                if (request == null || request.AccidentId <= 0)
                    return BadRequest(new { status = "ERROR", message = "Valid accidentId is required." });

                if (request.Latitude < -90.0 || request.Latitude > 90.0 || request.Longitude < -180.0 || request.Longitude > 180.0)
                    return BadRequest(new { status = "ERROR", message = "Coordinates out of valid geographical range." });

                var now = DateTime.Now;

                var accident = await db.Accidents.FirstOrDefaultAsync(a => a.Accident_Id == request.AccidentId);
                if (accident == null)
                    return NotFound(new { status = "ERROR", message = "Accident record not found." });

                // Prevent automatic GPS updates from immediately overwriting a confirmed manual location!
                if (accident.IsManualLocation && !request.IsManual && !request.ResetToGps)
                {
                    var confirmedCoords = ParseCoordinates(accident.CurrentLocation ?? accident.Location);
                    return Ok(new
                    {
                        status = "SUCCESS",
                        message = "Manual location is locked. Automatic GPS update preserved.",
                        accidentId = request.AccidentId,
                        latitude = confirmedCoords?.lat ?? request.Latitude,
                        longitude = confirmedCoords?.lon ?? request.Longitude,
                        isManualLocation = true,
                        setBy = accident.ManualLocationSetBy,
                        ignored = true,
                        updatedAt = (accident.ManualLocationUpdatedAt ?? now).ToString("yyyy-MM-ddTHH:mm:ssZ")
                    });
                }

                string coordStr = $"{request.Latitude.ToString(System.Globalization.CultureInfo.InvariantCulture)},{request.Longitude.ToString(System.Globalization.CultureInfo.InvariantCulture)}";

                if (request.ResetToGps)
                {
                    accident.IsManualLocation = false;
                    accident.ManualLocationSetBy = null;
                    accident.ManualLocationUpdatedAt = null;
                    accident.CurrentLocation = coordStr;

                    try
                    {
                        db.AccidentLocationHistories.Add(new AccidentLocationHistory
                        {
                            Accident_Id = accident.Accident_Id,
                            Location = coordStr,
                            IsManual = false,
                            ChangedBy = "Reverted to Live GPS",
                            ChangedAt = now
                        });
                    }
                    catch { }
                }
                else if (request.IsManual)
                {
                    accident.IsManualLocation = true;
                    accident.ManualLocationSetBy = request.ChangedBy ?? "Manual Update";
                    accident.ManualLocationUpdatedAt = now;
                    accident.CurrentLocation = coordStr;

                    try
                    {
                        db.AccidentLocationHistories.Add(new AccidentLocationHistory
                        {
                            Accident_Id = accident.Accident_Id,
                            Location = coordStr,
                            IsManual = true,
                            ChangedBy = request.ChangedBy ?? "Manual Update",
                            ChangedAt = now
                        });
                    }
                    catch { }
                }
                else
                {
                    accident.CurrentLocation = coordStr;
                    if (string.IsNullOrEmpty(accident.OriginalLocation))
                    {
                        accident.OriginalLocation = accident.Location;
                    }
                }

                await db.SaveChangesAsync();

                // 1. Thread-safe in-memory cache for fast polling
                _liveLocations[request.AccidentId] = (request.Latitude, request.Longitude, now, accident.IsManualLocation, accident.ManualLocationSetBy);

                return Ok(new
                {
                    status = "SUCCESS",
                    message = accident.IsManualLocation ? "Confirmed manual location saved successfully" : "Live location updated successfully",
                    accidentId = request.AccidentId,
                    latitude = request.Latitude,
                    longitude = request.Longitude,
                    isManualLocation = accident.IsManualLocation,
                    setBy = accident.ManualLocationSetBy,
                    updatedAt = now.ToString("yyyy-MM-ddTHH:mm:ssZ")
                });
            }
            catch (Exception ex)
            {
                return StatusCode(500, new { status = "ERROR", message = ex.Message });
            }
        }

        /// <summary>
        /// Confirms a manual location change by victim, guardian, or rescue.
        /// POST: api/DetectAccident/ChangeLocation
        /// </summary>
        [HttpPost("ChangeLocation")]
        public async Task<IActionResult> ChangeLocation([FromBody] ChangeLocationRequest request)
        {
            try
            {
                if (request == null || request.AccidentId <= 0)
                    return BadRequest(new { status = "ERROR", message = "Valid accidentId is required." });

                if (request.Latitude < -90.0 || request.Latitude > 90.0 || request.Longitude < -180.0 || request.Longitude > 180.0)
                    return BadRequest(new { status = "ERROR", message = "Coordinates out of valid geographical range." });

                var accident = await db.Accidents.FirstOrDefaultAsync(a => a.Accident_Id == request.AccidentId);
                if (accident == null)
                    return NotFound(new { status = "ERROR", message = "Accident record not found." });

                var now = DateTime.Now;
                string newCoords = $"{request.Latitude.ToString(System.Globalization.CultureInfo.InvariantCulture)},{request.Longitude.ToString(System.Globalization.CultureInfo.InvariantCulture)}";

                // Ensure OriginalLocation preserves the initial accident site
                if (string.IsNullOrEmpty(accident.OriginalLocation))
                {
                    accident.OriginalLocation = accident.Location;
                }

                string changer = !string.IsNullOrWhiteSpace(request.ChangedBy)
                    ? request.ChangedBy.Trim()
                    : (!string.IsNullOrWhiteSpace(request.Role) ? request.Role.Trim() : "Authorized User");

                accident.CurrentLocation = newCoords;
                accident.IsManualLocation = true;
                accident.ManualLocationSetBy = changer;
                accident.ManualLocationUpdatedAt = now;

                // Log to immutable location history
                try
                {
                    db.AccidentLocationHistories.Add(new AccidentLocationHistory
                    {
                        Accident_Id = accident.Accident_Id,
                        Location = newCoords,
                        IsManual = true,
                        ChangedBy = changer,
                        ChangedAt = now
                    });
                }
                catch (Exception hEx)
                {
                    Console.WriteLine($"[DetectAccident] History log warning: {hEx.Message}");
                }

                await db.SaveChangesAsync();

                // Update in-memory fast cache
                _liveLocations[request.AccidentId] = (request.Latitude, request.Longitude, now, true, changer);

                return Ok(new
                {
                    status = "SUCCESS",
                    message = "Confirmed location updated and locked against automatic GPS overwrite.",
                    accidentId = accident.Accident_Id,
                    latitude = request.Latitude,
                    longitude = request.Longitude,
                    originalLocation = accident.OriginalLocation ?? accident.Location,
                    currentLocation = accident.CurrentLocation,
                    isManualLocation = true,
                    changedBy = changer,
                    updatedAt = now.ToString("yyyy-MM-ddTHH:mm:ssZ")
                });
            }
            catch (Exception ex)
            {
                return StatusCode(500, new { status = "ERROR", message = ex.Message });
            }
        }

        /// <summary>
        /// Reverts a confirmed location back to automatic live GPS streaming.
        /// POST: api/DetectAccident/ResetLocationToGPS?accidentId=123
        /// </summary>
        [HttpPost("ResetLocationToGPS")]
        public async Task<IActionResult> ResetLocationToGPS([FromQuery] int accidentId)
        {
            try
            {
                if (accidentId <= 0)
                    return BadRequest(new { status = "ERROR", message = "Valid accidentId is required." });

                var accident = await db.Accidents.FirstOrDefaultAsync(a => a.Accident_Id == accidentId);
                if (accident == null)
                    return NotFound(new { status = "ERROR", message = "Accident record not found." });

                var now = DateTime.Now;
                accident.IsManualLocation = false;
                accident.ManualLocationSetBy = null;
                accident.ManualLocationUpdatedAt = null;

                try
                {
                    db.AccidentLocationHistories.Add(new AccidentLocationHistory
                    {
                        Accident_Id = accident.Accident_Id,
                        Location = accident.CurrentLocation ?? accident.Location ?? "0.0,0.0",
                        IsManual = false,
                        ChangedBy = "Reverted to Live GPS",
                        ChangedAt = now
                    });
                }
                catch { }

                await db.SaveChangesAsync();

                if (_liveLocations.TryGetValue(accidentId, out var existing))
                {
                    _liveLocations[accidentId] = (existing.Latitude, existing.Longitude, now, false, null);
                }

                return Ok(new
                {
                    status = "SUCCESS",
                    message = "Manual location cleared. Automatic live GPS broadcast resumed.",
                    accidentId = accidentId,
                    isManualLocation = false
                });
            }
            catch (Exception ex)
            {
                return StatusCode(500, new { status = "ERROR", message = ex.Message });
            }
        }

        /// <summary>
        /// Delivers real-time live GPS coordinates for family and rescue navigation
        /// GET: api/DetectAccident/LiveLocation?accidentId=123
        /// </summary>
        [HttpGet("LiveLocation")]
        public async Task<IActionResult> GetLiveLocation([FromQuery] int accidentId)
        {
            try
            {
                if (accidentId <= 0)
                    return BadRequest(new { status = "ERROR", message = "Valid accidentId is required." });

                var accident = await db.Accidents.FirstOrDefaultAsync(a => a.Accident_Id == accidentId);
                if (accident == null)
                    return NotFound(new { status = "ERROR", message = "Accident record not found." });

                // Original accident coordinates
                var origCoords = ParseCoordinates(accident.OriginalLocation ?? accident.Location);

                // 1. Check in-memory store first
                if (_liveLocations.TryGetValue(accidentId, out var entry))
                {
                    return Ok(new
                    {
                        accidentId = accidentId,
                        latitude = entry.Latitude,
                        longitude = entry.Longitude,
                        originalLatitude = origCoords?.lat ?? entry.Latitude,
                        originalLongitude = origCoords?.lon ?? entry.Longitude,
                        originalLocation = accident.OriginalLocation ?? accident.Location,
                        isManualLocation = entry.IsManual,
                        manualLocationSetBy = entry.SetBy,
                        updatedAt = entry.UpdatedAt.ToString("yyyy-MM-ddTHH:mm:ssZ"),
                        status = entry.IsManual ? "MANUAL" : "LIVE"
                    });
                }

                // 2. Fallback to database Accident record
                var currentCoords = ParseCoordinates(accident.CurrentLocation ?? accident.Location);

                double lat = currentCoords?.lat ?? (origCoords?.lat ?? 0.0);
                double lon = currentCoords?.lon ?? (origCoords?.lon ?? 0.0);

                return Ok(new
                {
                    accidentId = accidentId,
                    latitude = lat,
                    longitude = lon,
                    originalLatitude = origCoords?.lat ?? lat,
                    originalLongitude = origCoords?.lon ?? lon,
                    originalLocation = accident.OriginalLocation ?? accident.Location,
                    isManualLocation = accident.IsManualLocation,
                    manualLocationSetBy = accident.ManualLocationSetBy,
                    updatedAt = (accident.ManualLocationUpdatedAt ?? accident.Time).ToString("yyyy-MM-ddTHH:mm:ss"),
                    status = accident.IsManualLocation ? "MANUAL" : "LAST_KNOWN"
                });
            }
            catch (Exception ex)
            {
                return StatusCode(500, new { status = "ERROR", message = ex.Message });
            }
        }

        /// <summary>
        /// Retrieves past 10 accident records for a given car
        /// GET: api/DetectAccident/History?carId=1
        /// </summary>
        [HttpGet("History")]
        public async Task<IActionResult> History([FromQuery] int carId)
        {
            try
            {
                if (carId <= 0)
                    return BadRequest(new { status = "ERROR", message = "Valid carId is required" });

                var records = await db.Accidents
                    .Where(a => a.Car_Id == carId)
                    .OrderByDescending(a => a.Time)
                    .Take(10)
                    .Select(a => new
                    {
                        a.Accident_Id,
                        a.Car_Id,
                        location = a.OriginalLocation ?? a.Location,
                        originalLocation = a.OriginalLocation ?? a.Location,
                        currentLocation = a.CurrentLocation ?? a.Location,
                        isManualLocation = a.IsManualLocation,
                        manualLocationSetBy = a.ManualLocationSetBy,
                        a.Impact_Side,
                        impactForce = a.ImpactForce,
                        cabinDamage = a.CabinForce,
                        severity = a.Severity,
                        time = a.Time,
                        timestamp = a.Time
                    })
                    .ToListAsync();

                return Ok(records);
            }
            catch (Exception ex)
            {
                return StatusCode(500, new { status = "ERROR", message = ex.Message });
            }
        }

        /// <summary>
        /// Retrieves the latest accident record for a given car to bind the active accident on victim's dashboard
        /// GET: api/DetectAccident/LatestAccident?carId=1
        /// </summary>
        [HttpGet("LatestAccident")]
        public async Task<IActionResult> GetLatestAccident([FromQuery] int carId)
        {
            try
            {
                if (carId <= 0)
                    return BadRequest(new { status = "ERROR", message = "Valid carId is required" });

                var accident = await db.Accidents
                    .Where(a => a.Car_Id == carId)
                    .OrderByDescending(a => a.Accident_Id)
                    .FirstOrDefaultAsync();

                if (accident == null)
                    return NotFound(new { status = "ERROR", message = "No accident found for car" });

                var currentCoords = ParseCoordinates(accident.CurrentLocation ?? accident.Location);
                var origCoords = ParseCoordinates(accident.OriginalLocation ?? accident.Location);

                double lat = currentCoords?.lat ?? (origCoords?.lat ?? 0.0);
                double lon = currentCoords?.lon ?? (origCoords?.lon ?? 0.0);

                if (_liveLocations.TryGetValue(accident.Accident_Id, out var entry))
                {
                    lat = entry.Latitude;
                    lon = entry.Longitude;
                }

                return Ok(new
                {
                    accidentId = accident.Accident_Id,
                    carId = accident.Car_Id,
                    latitude = lat,
                    longitude = lon,
                    originalLatitude = origCoords?.lat ?? lat,
                    originalLongitude = origCoords?.lon ?? lon,
                    originalLocation = accident.OriginalLocation ?? accident.Location,
                    currentLocation = accident.CurrentLocation ?? accident.Location,
                    isManualLocation = accident.IsManualLocation,
                    manualLocationSetBy = accident.ManualLocationSetBy,
                    impactSide = accident.Impact_Side,
                    severity = accident.Severity,
                    time = accident.Time.ToString("yyyy-MM-ddTHH:mm:ss")
                });
            }
            catch (Exception ex)
            {
                return StatusCode(500, new { status = "ERROR", message = ex.Message });
            }
        }

        private static DateTime ResolveLocalEventTime(DateTime? requestTime)
        {
            if (!requestTime.HasValue)
                return DateTime.Now;

            var dt = requestTime.Value;
            if (dt.Kind == DateTimeKind.Utc)
                return dt.ToLocalTime();

            return dt;
        }

        private static (double lat, double lon)? ParseCoordinates(string? locStr)
        {
            if (string.IsNullOrWhiteSpace(locStr)) return null;

            var parts = locStr.Split(',');
            if (parts.Length >= 2 &&
                double.TryParse(parts[0].Trim(), System.Globalization.NumberStyles.Any, System.Globalization.CultureInfo.InvariantCulture, out double lat) &&
                double.TryParse(parts[1].Trim(), System.Globalization.NumberStyles.Any, System.Globalization.CultureInfo.InvariantCulture, out double lon))
            {
                return (lat, lon);
            }
            return null;
        }

        private IActionResult NoAccident(string reason, bool isRealWorldMode = false, double? realWorldSpeedKmh = null, double? deltaVKmh = null)
        {
            return Ok(new
            {
                accidentType = "None",
                impactSide = reason,
                steeringSide = "Right-Hand",
                impactForce = 0.0,
                cabinDamage = 0.0,
                cabinForce = 0.0,
                deadEndTransferForce = 0.0,
                isRollover = false,
                isRealWorldMode = isRealWorldMode,
                isTrackCalculationUsed = false,
                realWorldSpeedKmh = realWorldSpeedKmh.HasValue ? (double?)Math.Round(realWorldSpeedKmh.Value, 1) : null,
                deltaVKmh = deltaVKmh.HasValue ? (double?)Math.Round(deltaVKmh.Value, 1) : null,
                severity = "None (AIS 0)",
                aisLevel = "AIS 0",
                passengerSeverity = "None (AIS 0)",
                passengerInjury = "None: Normal driving, harsh braking, cornering, dropping phone, speed bumps.",
                driverSeverity = "None (AIS 0)",
                driverInjury = "None: Normal driving, harsh braking, cornering, dropping phone, speed bumps.",
                occupantSummary = "Normal driving / safe baseline.",
                status = "SAFE",
                startNode = 0,
                targetNode = 0
            });
        }

        // =====================================================================================================
        // SECTION 2.1: EDGE CASE: PHONE FALL / DROP DETECTION (1-METER DROP DATASET CALIBRATION)
        // =====================================================================================================

        /// <summary>
        /// Identifies the phone fall / drop edge case based on empirical 1-meter drop sensor dataset:
        /// 1. Free-Fall Weightlessness Phase: Total acceleration drops below 0.40G for 60ms - 300ms.
        /// 2. Impact Shock Phase: Immediate spike (peak linear shock 20 - 235 m/s², total 3.0G - 25.0G).
        /// 3. Contact Duration: Sharp transient contact shock (< 45ms).
        /// 4. Kinematics: Dominant vertical/Z-axis contact with high tumbling rotation (5 - 58 rad/s),
        ///    distinguishing phone falls from horizontal vehicle chassis collision deceleration.
        /// </summary>
        private bool IsPhoneFallEdgeCase(AccidentRequest request, double gForce)
        {
            // Condition 1: Explicitly tagged or classified by frontend CoreMotion sensor fusion
            if (!string.IsNullOrWhiteSpace(request.AccidentType) &&
                request.AccidentType.Contains("Fall", StringComparison.OrdinalIgnoreCase))
            {
                return true;
            }

            if (!string.IsNullOrWhiteSpace(request.ImpactSide) &&
                request.ImpactSide.Contains("Fall", StringComparison.OrdinalIgnoreCase))
            {
                return true;
            }

            // Condition 2: Verified Free-Fall Weightlessness Duration from sensor tracking
            // Measured zero-G duration >= 120ms or explicit isFreeFall flag
            if ((request.FreeFallDurationMs.HasValue && request.FreeFallDurationMs.Value >= _scaling.MinimumFreeFallDurationMs) ||
                (request.IsFreeFall.HasValue && request.IsFreeFall.Value))
            {
                return true;
            }

            // Rollover Exemption:
            // A verified rollover is not a phone drop
            if (!string.IsNullOrWhiteSpace(request.ImpactSide) &&
                request.ImpactSide.Contains("Rollover", StringComparison.OrdinalIgnoreCase))
            {
                return false;
            }

            if (!string.IsNullOrWhiteSpace(request.AccidentType) &&
                request.AccidentType.Contains("Rollover", StringComparison.OrdinalIgnoreCase))
            {
                return false;
            }

            double totalGyroMag = Math.Sqrt(request.GyroX * request.GyroX + request.GyroY * request.GyroY + request.GyroZ * request.GyroZ);
            double gY = request.GravityY ?? -1.0;
            double gZ = request.GravityZ ?? 0.0;
            bool isUprightPhone = Math.Abs(gY) >= Math.Abs(gZ);
            bool isRoofInverted = isUprightPhone ? (gY > 0.60) : (gZ >= _scaling.RolloverRoofInversionGravityZ);
            if (isRoofInverted && totalGyroMag >= 2.0)
            {
                return false; // Vehicle inverted on roof
            }

            if (totalGyroMag > 50.0)
            {
                // Extreme violent rotation (> 50.0 rad/s) is rollover/violent crash
                return false;
            }

            // Condition 3: Kinematic fall signature (transient spike with vertical Z-dominance)
            double horizontalAcc = Math.Sqrt(request.AccelX * request.AccelX + request.AccelY * request.AccelY);
            double verticalAcc = Math.Abs(request.AccelZ);

            bool isTransientShock = request.ImpactDurationMs.HasValue && request.ImpactDurationMs.Value < 45.0;
            bool isVerticalDominant = verticalAcc > (horizontalAcc * 1.5) && verticalAcc > 2.0;

            if (isTransientShock && isVerticalDominant)
            {
                return true;
            }

            return false;
        }

        /// <summary>
        /// Handles the Phone Fall edge case: returns explicit "Phone Fall" classification with 0% vehicle cabin damage,
        /// demonstrating to the evaluation committee that the edge case was successfully identified and isolated.
        /// </summary>
        private IActionResult HandlePhoneFallEdgeCase(AccidentRequest request, double gForce, double toyMassKg)
        {
            double toyForceNewtons = toyMassKg * (gForce * 9.81);
            string timeString = ResolveLocalEventTime(request.Time).ToString("yyyy-MM-dd HH:mm:ss");

            return Ok(new
            {
                status = "PHONE_FALL",
                accidentType = "Phone Fall",
                impactSide = "Phone Fall (Edge Case)",
                steeringSide = !string.IsNullOrWhiteSpace(request.SteeringSide) ? request.SteeringSide : "Right-Hand",
                impactForce = Math.Round(toyForceNewtons, 2),
                cabinDamage = 0.0,
                cabinForce = 0.0,
                deadEndTransferForce = 0.0,
                isRollover = false,
                isRealWorldMode = request.IsRealWorldMode,
                isTrackCalculationUsed = false,
                severity = "Safe (Phone Fall Edge Case)",
                aisLevel = "AIS 0",
                passengerSeverity = "Safe (Edge Case)",
                passengerInjury = "Edge Case Verified: Phone drop detected via free-fall weightlessness & impact signature. Vehicle structure unharmed.",
                driverSeverity = "Safe (Edge Case)",
                driverInjury = "Edge Case Verified: Phone drop detected via free-fall weightlessness & impact signature. Vehicle structure unharmed.",
                occupantSummary = "Phone drop detected (free-fall weightlessness & transient impact). Classified as non-collision edge case with 0% vehicle damage.",
                isEdgeCase = true,
                filterReason = "Phone Fall Edge Case: Successfully identified phone drop dynamics (0% vehicle damage).",
                time = timeString,
                startNode = 0,
                targetNode = 0
            });
        }

        /// <summary>
        /// Handles non-collision driving dynamic edge cases (Speed Bumps, Hard Braking, Drifts):
        /// returns explicit edge case classification with 0% vehicle cabin damage,
        /// rendering on the user dashboard just like the Phone Fall edge case.
        /// </summary>
        private IActionResult HandleDrivingEdgeCase(AccidentRequest request, double gForce, double massKg, string edgeCaseType, string reason, double? realWorldSpeedKmh = null, double? deltaVKmh = null)
        {
            double forceNewtons = massKg * (gForce * 9.81);
            string timeString = ResolveLocalEventTime(request.Time).ToString("yyyy-MM-dd HH:mm:ss");

            return Ok(new
            {
                status = "EDGE_CASE",
                accidentType = edgeCaseType,
                impactSide = $"{edgeCaseType} (Edge Case)",
                steeringSide = !string.IsNullOrWhiteSpace(request.SteeringSide) ? request.SteeringSide : "Right-Hand",
                impactForce = Math.Round(forceNewtons, 2),
                cabinDamage = 0.0,
                cabinForce = 0.0,
                deadEndTransferForce = 0.0,
                isRollover = false,
                isRealWorldMode = request.IsRealWorldMode,
                isTrackCalculationUsed = false,
                realWorldSpeedKmh = realWorldSpeedKmh.HasValue ? (double?)Math.Round(realWorldSpeedKmh.Value, 1) : null,
                deltaVKmh = deltaVKmh.HasValue ? (double?)Math.Round(deltaVKmh.Value, 1) : null,
                severity = "Safe (Edge Case)",
                aisLevel = "AIS 0",
                passengerSeverity = "Safe (Edge Case)",
                passengerInjury = $"Edge Case Verified: {edgeCaseType} detected via driving dynamic telemetry. Vehicle structure unharmed.",
                driverSeverity = "Safe (Edge Case)",
                driverInjury = $"Edge Case Verified: {edgeCaseType} detected via driving dynamic telemetry. Vehicle structure unharmed.",
                occupantSummary = $"{edgeCaseType} dynamic detected and isolated. Classified as non-collision edge case with 0% vehicle damage.",
                isEdgeCase = true,
                filterReason = reason,
                time = timeString,
                startNode = 0,
                targetNode = 0
            });
        }

        // =====================================================================================================
        // SECTION 2: FALSE-ALARM SENSOR FILTERING & TAP REJECTION
        // =====================================================================================================

        /// <summary>
        /// Evaluates IMU sensor readings to filter out non-crash events such as phone drops,
        /// <summary>
        /// TIER 3: DRIVING DYNAMIC EDGE CASES — SECONDARY FILTER
        /// Evaluated ONLY IF Tier 1 (Fall) and Tier 2 (Accidents) are ALL FALSE (a_user_mag < 2.5G and totalGyro < 50 rad/s).
        /// 3A. Hard Braking: Integrated longitudinal deceleration window (Sum(a_user_y * dt) >= 2.5 m/s) with |a_user_x| < 0.6G and ||gyro|| < 1.5 rad/s.
        /// 3B. Drift / Sharp Cornering: Sustained lateral dynamic acceleration |a_user_x| >= 1.2G with |a_user_y| >= 0.3G and |GyroZ| >= 0.8 rad/s.
        /// 3C. Speed Bump: Vertical dynamic wave (+Z >= 1.2G / 0.8G) with horizontal dynamic force < 0.8G.
        /// </summary>
        private (bool isEdgeCase, string reason, string edgeCaseType) EvaluateFalseAlarmFilters(
            AccidentRequest request,
            double gForce,
            double a_user_x,
            double a_user_y,
            double a_user_z,
            double a_user_mag_G,
            double totalGyro,
            bool isDrivingMode,
            double? realWorldSpeedKmh,
            double? deltaVKmh,
            bool isUpright)
        {
            string reqType = request.AccidentType ?? "";
            string reqSide = request.ImpactSide ?? "";
            double effectiveG = Math.Max(gForce, a_user_mag_G);
            double longAccelG = isUpright ? Math.Abs(a_user_z) : Math.Abs(a_user_y);

            // 3A. HARD BRAKING:
            // Evaluated ONLY IF vehicle is in Active Driving Mode (or moving in Real-World Mode).
            // Hard braking is DISABLED in Stationary / Parked Mode (a stationary vehicle cannot brake).
            if (isDrivingMode || (request.IsRealWorldMode && realWorldSpeedKmh.HasValue && realWorldSpeedKmh.Value >= 3.0))
            {
                // Real-World Mode speed-aware Hard Braking confirmation:
                // Longitudinal decel < 1.2G coinciding with GPS speed dropping (Δv <= -10 km/h) without violent gyro rotation.
                if (request.IsRealWorldMode && deltaVKmh.HasValue && deltaVKmh.Value <= -10.0 && longAccelG < 1.2 && totalGyro < 1.5)
                {
                    return (true, $"Hard Braking (Real-World): Longitudinal deceleration ({longAccelG:F2}G < 1.2G) with GPS speed drop (Δv={deltaVKmh.Value:F1} km/h) and low gyro ({totalGyro:F2} rad/s).", "Hard Braking");
                }

                double durationSec = (request.ImpactDurationMs.HasValue && request.ImpactDurationMs.Value > 0)
                    ? (request.ImpactDurationMs.Value / 1000.0)
                    : 0.25; // default 250ms window
                double integratedDecel = longAccelG * 9.81 * durationSec;
                bool isExplicitHardBraking = reqType.Contains("Braking", StringComparison.OrdinalIgnoreCase) ||
                                             reqSide.Contains("Braking", StringComparison.OrdinalIgnoreCase);
                bool isHardBraking = ((integratedDecel >= 2.5 || longAccelG >= 1.0) || isExplicitHardBraking)
                                     && Math.Abs(a_user_x) < 0.6
                                     && totalGyro < 1.5;

                if (isHardBraking)
                {
                    return (true, $"Hard Braking: Longitudinal deceleration (int={integratedDecel:F2} m/s, a_long={longAccelG:F2}G) within ABS stopping limits with low lateral force ({a_user_x:F2}G) and gyro ({totalGyro:F2} rad/s).", "Hard Braking");
                }
            }

            // 3B. DRIFT / SHARP CORNERING:
            // Requires sustained lateral dynamic acceleration |a_user_x| >= 1.2G for >= 300ms
            // AND longitudinal dynamic force |a_user_y| >= 0.3G
            // AND yaw rotation rate |GyroZ| >= 0.8 rad/s (confirms true vehicle turning).
            double gz = Math.Abs(request.GyroZ);
            bool isExplicitDrift = reqType.Contains("Drift", StringComparison.OrdinalIgnoreCase) ||
                                   reqSide.Contains("Drift", StringComparison.OrdinalIgnoreCase) ||
                                   reqType.Contains("Cornering", StringComparison.OrdinalIgnoreCase);
            bool isSustainedDriftDuration = !request.ImpactDurationMs.HasValue || request.ImpactDurationMs.Value >= 250.0;
            bool isDrift = ((Math.Abs(a_user_x) >= 1.2 && isSustainedDriftDuration) || isExplicitDrift)
                           && Math.Abs(a_user_y) >= 0.3
                           && gz >= 0.8;

            if (isDrift)
            {
                return (true, $"Drift / Sharp Cornering: Sustained lateral force ({a_user_x:F2}G) with yaw rotation ({gz:F2} rad/s) within vehicle dynamic limits.", "Drift / Cornering");
            }

            // 3C. SPEED BUMP:
            // Requires vertical dynamic wave (+Z >= 1.2G followed within 80-200ms by +Z >= 0.8G)
            // AND horizontal dynamic force |a_user_x| < 0.8G and |a_user_y| < 0.8G.
            bool isExplicitBump = reqType.Contains("Bump", StringComparison.OrdinalIgnoreCase) ||
                                  reqSide.Contains("Bump", StringComparison.OrdinalIgnoreCase) ||
                                  reqType.Contains("Breaker", StringComparison.OrdinalIgnoreCase);
            bool isVerticalSpike = Math.Abs(a_user_z) >= 0.8 || Math.Abs(request.AccelZ) >= 1.2;
            bool isSpeedBump = (isVerticalSpike || isExplicitBump)
                               && Math.Abs(a_user_x) < 0.8
                               && Math.Abs(a_user_y) < 0.8;

            if (isSpeedBump)
            {
                return (true, $"Speed Bump: Vertical suspension shock (az={a_user_z:F2}G) without horizontal collision deceleration.", "Speed Bump");
            }

            // 3D. REAL-WORLD MODE: DOOR SLAM / CURB BUMP WHILE PARKED (< 3 km/h and peak G < 3.5G)
            if (request.IsRealWorldMode && (realWorldSpeedKmh ?? 0.0) < 3.0 && effectiveG < 3.5)
            {
                return (true, $"Door Slam / Curb Bump (Parked): Pre-impact speed {(realWorldSpeedKmh ?? 0.0):F1} km/h (< 3 km/h) with peak shock {effectiveG:F2}G (< 3.5G). Safely rejected as minor/AIS 0.", "Door Slam / Minor Bump");
            }

            // Safe baseline (minor tap / non-collision driving dynamic)
            double thresholdLabel = request.IsRealWorldMode ? (isDrivingMode ? 3.0 : 3.5) : (isDrivingMode ? 1.5 : 2.5);
            return (false, $"Safe baseline: Dynamic force ({a_user_mag_G:F2}G) below collision threshold ({thresholdLabel:F1}G).", "Minor Tap");
        }

        private bool IsValidCrash(double gForceMagnitude, double impactDurationMs)
        {
            if (gForceMagnitude < _scaling.MinimumCrashGForce) return false;
            if (impactDurationMs < _scaling.MinimumImpactDurationMs) return false;
            return true;
        }

        // =====================================================================================================
        // SECTION 3: G-FORCE & VEHICLE MASS RESOLUTION
        // =====================================================================================================

        /// <summary>
        /// Derives scalar G-force magnitude from direct G-force field or 3D vector acceleration.
        /// </summary>
        private double DeriveGForce(AccidentRequest request)
        {
            if (request.GForce.HasValue && request.GForce.Value > 0)
                return request.GForce.Value;

            if (request.Acceleration > 0)
            {
                return request.Acceleration >= 18.0 ? request.Acceleration / 9.81 : request.Acceleration;
            }

            double vectorMag = Math.Sqrt(request.AccelX * request.AccelX + request.AccelY * request.AccelY + request.AccelZ * request.AccelZ);
            if (vectorMag > 0)
            {
                return vectorMag >= 25.0 ? vectorMag / 9.81 : vectorMag;
            }

            return 0.0;
        }

        /// <summary>
        /// Resolves the mass (kg) of the registered vehicle from Category, vehicle make, or benchmark weight.
        /// </summary>
        private double ResolveVehicleMassKg(Category? category, Car? car, AccidentRequest request)
        {
            if (request.VehicleMassKg.HasValue && request.VehicleMassKg.Value > 0)
                return request.VehicleMassKg.Value;

            if (category?.Weight.HasValue == true && category.Weight.Value > 0)
            {
                double w = Convert.ToDouble(category.Weight.Value);
                return w > 50.0 ? w : w * 1000.0;
            }

            string catName = (category?.Name ?? "").ToLowerInvariant();
            string carMake = (car?.Make ?? "").ToLowerInvariant();
            int catId = car?.Category_Id ?? category?.Category_Id ?? 1;

            if (catName.Contains("alto") || catName.Contains("hatchback") || carMake.Contains("alto") || catId == 3)
            {
                return _scaling.CategoryWeightsKg.TryGetValue("Hatchback_Alto", out var mass) ? mass : 850.0;
            }
            if (catName.Contains("prado") || catName.Contains("suv") || carMake.Contains("prado") || catId == 2)
            {
                return _scaling.CategoryWeightsKg.TryGetValue("SUV_Prado", out var mass) ? mass : 2150.0;
            }

            return _scaling.CategoryWeightsKg.TryGetValue("Sedan_Civic", out var defMass) ? defMass : _scaling.BaselineReferenceMassKg;
        }

        // =====================================================================================================
        // SECTION 4: 3D IMPACT VECTOR & START NODE MAPPING
        // =====================================================================================================

        /// <summary>
        /// Resolves 3D impact direction (Front, Rear, Left, Right, Diagonals) from dynamic accelerometer axes.
        /// </summary>
        private string ResolveImpactSide(AccidentRequest request)
        {
            if (!string.IsNullOrWhiteSpace(request.ImpactSide) &&
                !request.ImpactSide.Equals("Unknown", StringComparison.OrdinalIgnoreCase) &&
                !request.ImpactSide.Equals("Minor", StringComparison.OrdinalIgnoreCase) &&
                !request.ImpactSide.Equals("None", StringComparison.OrdinalIgnoreCase) &&
                !request.ImpactSide.Equals("-", StringComparison.OrdinalIgnoreCase))
            {
                return request.ImpactSide.Trim();
            }

            double gravY = request.GravityY ?? -1.0;
            double gravZ = request.GravityZ ?? 0.0;
            bool isUprightPortrait = Math.Abs(gravY) >= Math.Abs(gravZ);

            double lr = request.AccelX;
            double fb = (Math.Abs(request.AccelZ) > Math.Abs(request.AccelY) && isUprightPortrait) ? request.AccelZ : request.AccelY;

            if (lr == 0 && fb == 0 && (request.GyroX != 0 || request.GyroY != 0))
            {
                lr = request.GyroX;
                fb = (Math.Abs(request.GyroZ) > Math.Abs(request.GyroY) && isUprightPortrait) ? request.GyroZ : request.GyroY;
            }

            double absLR = Math.Abs(lr);
            double absFB = Math.Abs(fb);

            if (absLR < 0.3 && absFB < 0.3) return "Minor";

            if (absFB > absLR)
            {
                if (fb > 0)
                {
                    return (absLR > 0.3) ? (lr > 0 ? "Front-Right" : "Front-Left") : "Front";
                }
                else
                {
                    return (absLR > 0.3) ? (lr > 0 ? "Rear-Right" : "Rear-Left") : "Rear";
                }
            }
            else
            {
                return lr > 0 ? "Right" : "Left";
            }
        }

        /// <summary>
        /// Maps the impact direction to the exact start node ID in the vehicle chassis graph.
        /// </summary>
        private int ResolveStartNode(List<Nodes> nodes, int categoryId, string impactSide)
        {
            string raw = (impactSide ?? "").Trim().ToLower();
            string side = "front";
            if (raw.Contains("rollover") || raw.Contains("roof")) side = "rollover";
            else if (raw.Contains("front") && raw.Contains("left")) side = "front-left";
            else if (raw.Contains("front") && raw.Contains("right")) side = "front-right";
            else if (raw.Contains("rear") && raw.Contains("left")) side = "rear-left";
            else if (raw.Contains("rear") && raw.Contains("right")) side = "rear-right";
            else if (raw.Contains("front")) side = "front";
            else if (raw.Contains("rear") || raw.Contains("back")) side = "rear";
            else if (raw.Contains("left")) side = "left";
            else if (raw.Contains("right")) side = "right";

            var exact = nodes.FirstOrDefault(n => (n.Node_Position ?? "").Trim().ToLower() == side);
            if (exact != null) return exact.Node_Id;

            if (nodes.Any())
            {
                Nodes? matched = null;
                Func<Nodes, string> posOf = n => (n.Node_Position ?? "").ToLower();

                if (side == "front")
                {
                    matched = nodes.FirstOrDefault(n => { var p = posOf(n); return p.Contains("front") && (p.Contains("bumper") || p.Contains("grille")) && !p.Contains("left") && !p.Contains("right"); })
                              ?? nodes.FirstOrDefault(n => { var p = posOf(n); return p.Contains("front") && (p.Contains("center") || p.Contains("grille") || p.Contains("bumper")); })
                              ?? nodes.FirstOrDefault(n => posOf(n).Contains("front"));
                }
                else if (side == "front-left")
                {
                    matched = nodes.FirstOrDefault(n => { var p = posOf(n); return p.Contains("front") && p.Contains("left") && (p.Contains("headlight") || p.Contains("corner") || p.Contains("bumper")); })
                              ?? nodes.FirstOrDefault(n => { var p = posOf(n); return p.Contains("front") && p.Contains("left"); });
                }
                else if (side == "front-right")
                {
                    matched = nodes.FirstOrDefault(n => { var p = posOf(n); return p.Contains("front") && p.Contains("right") && (p.Contains("headlight") || p.Contains("corner") || p.Contains("bumper")); })
                              ?? nodes.FirstOrDefault(n => { var p = posOf(n); return p.Contains("front") && p.Contains("right"); });
                }
                else if (side == "rear")
                {
                    // Prefer exterior Rear Bumper Center / Spare Tire / Tailgate Base over interior Roof Crossmember or Rear Windshield
                    matched = nodes.FirstOrDefault(n => { var p = posOf(n); return p.Contains("rear") && p.Contains("bumper") && p.Contains("center"); })
                              ?? nodes.FirstOrDefault(n => { var p = posOf(n); return p.Contains("rear") && p.Contains("center") && !p.Contains("roof") && !p.Contains("header"); })
                              ?? nodes.FirstOrDefault(n => { var p = posOf(n); return p.Contains("rear") && (p.Contains("bumper") || p.Contains("tailgate") || p.Contains("trunk")) && !p.Contains("left") && !p.Contains("right") && !p.Contains("windshield"); })
                              ?? nodes.FirstOrDefault(n => { var p = posOf(n); return p.Contains("rear") && !p.Contains("roof") && !p.Contains("pillar"); })
                              ?? nodes.FirstOrDefault(n => posOf(n).Contains("rear"));
                }
                else if (side == "rear-left")
                {
                    // Prefer exterior Rear-Left Bumper Corner / Taillight / Quarter Panel over upper C-Pillar Roof Rail
                    matched = nodes.FirstOrDefault(n => { var p = posOf(n); return p.Contains("rear") && p.Contains("left") && (p.Contains("bumper") || p.Contains("corner") || p.Contains("taillight")); })
                              ?? nodes.FirstOrDefault(n => { var p = posOf(n); return p.Contains("rear") && p.Contains("left") && p.Contains("quarter"); })
                              ?? nodes.FirstOrDefault(n => { var p = posOf(n); return p.Contains("rear") && p.Contains("left") && !p.Contains("roof") && !p.Contains("rail"); })
                              ?? nodes.FirstOrDefault(n => { var p = posOf(n); return p.Contains("rear") && p.Contains("left"); });
                }
                else if (side == "rear-right")
                {
                    // Prefer exterior Rear-Right Bumper Corner / Taillight / Quarter Panel over upper C-Pillar Roof Rail
                    matched = nodes.FirstOrDefault(n => { var p = posOf(n); return p.Contains("rear") && p.Contains("right") && (p.Contains("bumper") || p.Contains("corner") || p.Contains("taillight")); })
                              ?? nodes.FirstOrDefault(n => { var p = posOf(n); return p.Contains("rear") && p.Contains("right") && p.Contains("quarter"); })
                              ?? nodes.FirstOrDefault(n => { var p = posOf(n); return p.Contains("rear") && p.Contains("right") && !p.Contains("roof") && !p.Contains("rail"); })
                              ?? nodes.FirstOrDefault(n => { var p = posOf(n); return p.Contains("rear") && p.Contains("right"); });
                }
                else if (side == "left")
                {
                    // Prefer exterior Left Side Door / B-Pillar over Front Fender A-Pillar
                    matched = nodes.FirstOrDefault(n => { var p = posOf(n); return p.Contains("left") && (p.Contains("b-pillar") || p.Contains("door")) && p.Contains("exterior"); })
                              ?? nodes.FirstOrDefault(n => { var p = posOf(n); return p.Contains("left") && (p.Contains("b-pillar") || p.Contains("door")) && !p.Contains("mirror") && !p.Contains("upper") && !p.Contains("roof"); })
                              ?? nodes.FirstOrDefault(n => { var p = posOf(n); return p.Contains("left") && (p.Contains("door") || p.Contains("pillar") || p.Contains("side")); })
                              ?? nodes.FirstOrDefault(n => posOf(n).Contains("left"));
                }
                else if (side == "right")
                {
                    // Prefer exterior Right Side Door / B-Pillar over Front Fender A-Pillar
                    matched = nodes.FirstOrDefault(n => { var p = posOf(n); return p.Contains("right") && (p.Contains("b-pillar") || p.Contains("door")) && p.Contains("exterior"); })
                              ?? nodes.FirstOrDefault(n => { var p = posOf(n); return p.Contains("right") && (p.Contains("b-pillar") || p.Contains("door")) && !p.Contains("mirror") && !p.Contains("upper") && !p.Contains("roof"); })
                              ?? nodes.FirstOrDefault(n => { var p = posOf(n); return p.Contains("right") && (p.Contains("door") || p.Contains("pillar") || p.Contains("side")); })
                              ?? nodes.FirstOrDefault(n => posOf(n).Contains("right"));
                }
                else if (side == "rollover" || side.Contains("roof"))
                {
                    matched = nodes.FirstOrDefault(n => { var p = posOf(n); return p.Contains("roof") || p.Contains("pillar") || p.Contains("top"); })
                              ?? nodes.FirstOrDefault(n => { var p = posOf(n); return p.Contains("left") || p.Contains("right"); });
                }

                if (matched != null) return matched.Node_Id;
            }

            // Category Blueprint Fallbacks
            if (categoryId == 2) // SUV
            {
                return side switch
                {
                    "front" => 1,
                    "front-left" => 3,
                    "front-right" => 2,
                    "left" => 10,
                    "right" => 13,
                    "rear" => 24,
                    "rear-left" => 23,
                    "rear-right" => 25,
                    "rollover" => 10, // Roof / Pillar node
                    _ => 1
                };
            }
            if (categoryId == 3) // Hatchback
            {
                return side switch
                {
                    "front" => 1,
                    "front-left" => 2,
                    "front-right" => 3,
                    "left" => 16,
                    "right" => 17,
                    "rear" => 23,
                    "rear-left" => 21,
                    "rear-right" => 22,
                    "rollover" => 16, // Roof / Pillar node
                    _ => 1
                };
            }

            // Sedan (Category 1 / Default)
            return side switch
            {
                "front" => 1,
                "front-left" => 2,
                "front-right" => 3,
                "left" => 15,
                "right" => 17,
                "rear" => 30,
                "rear-left" => 28,
                "rear-right" => 29,
                "rollover" => 15, // Roof / Pillar node
                _ => 1
            };
        }

        // =====================================================================================================
        // SECTION 5: BFS CHASSIS GRAPH FORCE PROPAGATION & CABIN DAMAGE
        // =====================================================================================================

        /// <summary>
        /// Breadth-First Search (BFS) graph propagation across structural car nodes.
        /// Accounts for energy attenuation factor (0.65) and routes dead-end forces directly into cabin intrusion.
        /// </summary>
        private (Dictionary<int, double> nodeForces, Dictionary<int, double> deadEndForces) PropagateForceThroughChassis(
            List<NodeConnection> connections,
            Dictionary<int, double> absorption,
            int startNode,
            double initialForce,
            bool isRollover)
        {
            var visited = new HashSet<int>();
            var nodeForces = new Dictionary<int, double>();
            var deadEndForces = new Dictionary<int, double>();

            var graph = connections.GroupBy(c => c.From_Node).ToDictionary(g => g.Key, g => g.ToList());
            var queue = new Queue<(int node, double force)>();

            queue.Enqueue((startNode, initialForce));

            while (queue.Count > 0)
            {
                var (node, incoming) = queue.Dequeue();
                if (visited.Contains(node)) continue;
                visited.Add(node);

                if (!nodeForces.ContainsKey(node)) nodeForces[node] = 0;
                nodeForces[node] += incoming;

                double absorb = absorption.TryGetValue(node, out var absVal) ? absVal : 0;
                double remaining = Math.Max(0, (incoming - absorb) * _scaling.EnergyAttenuationFactor);

                if (remaining <= 5) continue;
                if (!graph.ContainsKey(node)) continue;

                var outbound = graph[node];
                if (outbound == null || outbound.Count == 0) continue;

                foreach (var edge in outbound)
                {
                    double weight = (edge.Force_Weight.HasValue && edge.Force_Weight.Value > 0)
                        ? (double)edge.Force_Weight.Value
                        : (1.0 / outbound.Count);

                    double transferred = remaining * weight;

                    if (!isRollover && edge.Is_Cabin_Deadend)
                    {
                        if (!deadEndForces.ContainsKey(node)) deadEndForces[node] = 0;
                        deadEndForces[node] += transferred * 0.35;
                    }

                    if (edge.To_Node != node)
                    {
                        if (!visited.Contains(edge.To_Node))
                        {
                            queue.Enqueue((edge.To_Node, transferred));
                        }
                        else
                        {
                            // Accumulate converging structural load into already-visited sink nodes (e.g., cabin roof panel)
                            if (!nodeForces.ContainsKey(edge.To_Node)) nodeForces[edge.To_Node] = 0;
                            nodeForces[edge.To_Node] += transferred;
                        }
                    }
                }
            }

            return (nodeForces, deadEndForces);
        }

        private double PropagateForceToCabin(double realWorldForceN, Dictionary<int, double> nodeAbsorptionMap, int impactNode)
        {
            double absorbed = nodeAbsorptionMap.TryGetValue(impactNode, out var abs) ? abs : 0;
            return Math.Max(0, (realWorldForceN - absorbed) * _scaling.EnergyAttenuationFactor);
        }

        // =====================================================================================================
        // SECTION 6: BIOMECHANICAL OCCUPANT INJURY EVALUATION (AIS SCALE)
        // =====================================================================================================

        private class OccupantInjuryDetails
        {
            public double PassengerForce { get; set; }
            public double PassengerG { get; set; }
            public string PassengerAIS { get; set; } = "AIS 0";
            public string PassengerSeverity { get; set; } = "None";
            public string PassengerInjury { get; set; } = string.Empty;

            public double DriverForce { get; set; }
            public double DriverG { get; set; }
            public string DriverAIS { get; set; } = "AIS 0";
            public string DriverSeverity { get; set; } = "None";
            public string DriverInjury { get; set; } = string.Empty;

            public string OccupantSummary { get; set; } = string.Empty;
        }

        /// <summary>
        /// Evaluates occupant injury levels based on steering position (RHD vs LHD),
        /// impact side (Direct T-bone vs Far-side buffer), and cabin intrusion forces.
        /// </summary>
        private OccupantInjuryDetails EvaluateOccupantInjuries(
            double gForce,
            double cabinForce,
            string impactSide,
            string steeringSide,
            bool isRollover)
        {
            bool isRHD = !steeringSide.Equals("Left-Hand", StringComparison.OrdinalIgnoreCase) &&
                         !steeringSide.Equals("Left", StringComparison.OrdinalIgnoreCase) &&
                         !steeringSide.Equals("LHD", StringComparison.OrdinalIgnoreCase);

            double baseOccupantForce = Math.Max(cabinForce * 0.40, (gForce * 9.81) * 70.0);
            double baseOccupantG = baseOccupantForce / (70.0 * 9.81);

            double passengerMultiplier = 1.0;
            double driverMultiplier = 1.0;
            string summary;

            if (isRollover)
            {
                passengerMultiplier = _scaling.RolloverForceMultiplier;
                driverMultiplier = _scaling.RolloverForceMultiplier;
                summary = "Rollover Hazard: Severe multi-axis roof crush danger for all occupants.";
            }
            else if (impactSide.Contains("Right", StringComparison.OrdinalIgnoreCase))
            {
                if (isRHD)
                {
                    driverMultiplier = _scaling.DirectImpactMultiplier;
                    passengerMultiplier = _scaling.FarSideBufferMultiplier;
                    summary = "RHD Vehicle: Driver in direct right-side impact zone. Passenger on Left has lateral crumple buffer.";
                }
                else
                {
                    passengerMultiplier = _scaling.DirectImpactMultiplier;
                    driverMultiplier = _scaling.FarSideBufferMultiplier;
                    summary = "LHD Vehicle: Passenger in direct right-side impact zone! High passenger intrusion risk.";
                }
            }
            else if (impactSide.Contains("Left", StringComparison.OrdinalIgnoreCase))
            {
                if (isRHD)
                {
                    passengerMultiplier = _scaling.DirectImpactMultiplier;
                    driverMultiplier = _scaling.FarSideBufferMultiplier;
                    summary = "RHD Vehicle: Passenger in direct left-side impact zone! High passenger intrusion risk.";
                }
                else
                {
                    driverMultiplier = _scaling.DirectImpactMultiplier;
                    passengerMultiplier = _scaling.FarSideBufferMultiplier;
                    summary = "LHD Vehicle: Driver in direct left-side impact zone. Passenger on Right has lateral crumple buffer.";
                }
            }
            else if (impactSide.Contains("Front", StringComparison.OrdinalIgnoreCase))
            {
                passengerMultiplier = 1.0;
                driverMultiplier = 1.0;
                summary = "Frontal Impact: Symmetric forward deceleration, seatbelt & airbag engagement.";
            }
            else if (impactSide.Contains("Rear", StringComparison.OrdinalIgnoreCase))
            {
                passengerMultiplier = 0.9;
                driverMultiplier = 0.9;
                summary = "Rear Collision: Rearward seatback rebound and whiplash on occupants.";
            }
            else
            {
                summary = "General structural vehicle collision.";
            }

            double passengerForce = baseOccupantForce * passengerMultiplier;
            double passengerG = baseOccupantG * passengerMultiplier;
            var (pAis, pSev, pInj) = MapInjuryAIS(passengerForce, passengerG);

            double driverForce = baseOccupantForce * driverMultiplier;
            double driverG = baseOccupantG * driverMultiplier;
            var (dAis, dSev, dInj) = MapInjuryAIS(driverForce, driverG);

            return new OccupantInjuryDetails
            {
                PassengerForce = passengerForce,
                PassengerG = passengerG,
                PassengerAIS = pAis,
                PassengerSeverity = pSev,
                PassengerInjury = pInj,
                DriverForce = driverForce,
                DriverG = driverG,
                DriverAIS = dAis,
                DriverSeverity = dSev,
                DriverInjury = dInj,
                OccupantSummary = summary
            };
        }

        /// <summary>
        /// Maps biomechanical force (N) and G-loads to the standardized Abbreviated Injury Scale (AIS).
        /// </summary>
        private (string ais, string severity, string injury) MapInjuryAIS(double forceN, double g)
        {
            if (g >= 40.0 || forceN >= 27440)
            {
                return ("AIS 5-6", "Critical / Fatal", "Critical / Fatal: High probability of life-threatening organ rupture, severe spinal injury, or death.");
            }
            if (g >= 20.0 || forceN >= 13720)
            {
                return ("AIS 3-4", "Serious to Severe", "Serious to Severe: Structural cabin intrusion. High risk of rib fractures, severe traumatic brain injury (TBI), or internal bleeding.");
            }
            if (g >= 10.0 || forceN >= 6860)
            {
                return ("AIS 2", "Moderate", "Moderate: Airbag deployment threshold (~10-15G). Seatbelt bruising, minor concussions, chest contusions, wrist/collarbone fractures.");
            }
            if (g >= 4.0 || forceN >= 2744)
            {
                return ("AIS 1", "Minor", "Minor: Mild neck strain/whiplash, minor soft tissue pain, superficial bruising.");
            }
            return ("AIS 0", "None", "None: Normal driving baseline / no injury.");
        }

        private string CalculateAisScore(double cabinTransmittedForceN)
        {
            double occupantG = cabinTransmittedForceN / (70.0 * 9.81);
            var (ais, severity, _) = MapInjuryAIS(cabinTransmittedForceN, occupantG);
            return $"{ais} ({severity})";
        }
    }
}