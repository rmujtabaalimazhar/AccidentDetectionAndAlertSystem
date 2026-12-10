

using System.ComponentModel.DataAnnotations;

namespace Accident_Detection_Backend.Models
{
    public class AccidentRequest
    {
        [Required]
        public int CarId { get; set; }

        // Fallback for snake_case JSON requests (e.g. Car_Id)
        public int? Car_Id
        {
            get => CarId;
            set { if (value.HasValue && value.Value > 0) CarId = value.Value; }
        }

        public string? AccidentType { get; set; }
        public string? ImpactSide { get; set; }
        public string? SteeringSide { get; set; }
        public string? Steering_Side
        {
            get => SteeringSide;
            set { if (!string.IsNullOrWhiteSpace(value)) SteeringSide = value; }
        }
        public string? Severity { get; set; }
        public DateTime? Time { get; set; }

        // Linear Acceleration Vectors
        public double Acceleration { get; set; }
        public double AccelX { get; set; }
        public double AccelY { get; set; }
        public double AccelZ { get; set; }

        // Gyroscope data
        public double GyroX { get; set; }
        public double GyroY { get; set; }
        public double GyroZ { get; set; }

        // Location info
        public string? Location { get; set; }
        public double Latitude { get; set; }
        public double Longitude { get; set; }
        public bool IsManualLocation { get; set; } = false;
        public string? ManualLocationSetBy { get; set; }

        // Scaling & Edge-Case Telemetry (Toy Testing Rig & Dynamic Scaling)
        public double? ImpactDurationMs { get; set; }
        public double? GForce { get; set; }
        public double? ToyMassKg { get; set; }
        public double? VehicleMassKg { get; set; }

        // Phone Fall Edge Case Telemetry (Calibrated from 1m Drop Dataset)
        public double? FreeFallDurationMs { get; set; }
        public bool? IsFreeFall { get; set; }

        // Rollover & Roof Inversion Telemetry (Calibrated from 360° Lateral Rollover Dataset)
        public double? GravityX { get; set; }
        public double? GravX
        {
            get => GravityX;
            set { if (value.HasValue) GravityX = value.Value; }
        }
        public double? GravityY { get; set; }
        public double? GravY
        {
            get => GravityY;
            set { if (value.HasValue) GravityY = value.Value; }
        }
        public double? GravityZ { get; set; }
        public double? GravZ
        {
            get => GravityZ;
            set { if (value.HasValue) GravityZ = value.Value; }
        }

        // Test Track Distance and Time Telemetry
        public double? ElapsedTimeSeconds { get; set; }
        public double? Elapsed_Time_Seconds
        {
            get => ElapsedTimeSeconds;
            set { if (value.HasValue) ElapsedTimeSeconds = value.Value; }
        }
        public double? TrackDistanceMeters { get; set; } = 4.0;
        public double? Track_Distance_Meters
        {
            get => TrackDistanceMeters;
            set { if (value.HasValue) TrackDistanceMeters = value.Value; }
        }

        // Dual-Scenario Mode Telemetry (Stationary Mode vs. Active Driving Mode)
        public bool IsDrivingMode { get; set; } = false;
        public bool? Is_Driving_Mode
        {
            get => IsDrivingMode;
            set { if (value.HasValue) IsDrivingMode = value.Value; }
        }

        public bool IsManualHardBrake { get; set; } = false;
        public bool? Is_Manual_Hard_Brake
        {
            get => IsManualHardBrake;
            set { if (value.HasValue) IsManualHardBrake = value.Value; }
        }

        // Runtime Dynamic Threshold (Parked vs Driving Mode)
        public double? CustomThresholdG { get; set; }
        public double? Custom_Threshold_G
        {
            get => CustomThresholdG;
            set { if (value.HasValue) CustomThresholdG = value.Value; }
        }

        // Dual-Mode Telemetry (Demo 1:10 Track Mode vs. Real-World Full-Size Car Mode)
        public bool IsRealWorldMode { get; set; } = false;
        public bool? Is_Real_World_Mode
        {
            get => IsRealWorldMode;
            set { if (value.HasValue) IsRealWorldMode = value.Value; }
        }

        public double? RealSpeedMs { get; set; }
        public double? Real_Speed_Ms
        {
            get => RealSpeedMs;
            set { if (value.HasValue) RealSpeedMs = value.Value; }
        }

        public double? DeltaVMs { get; set; }
        public double? Delta_V_Ms
        {
            get => DeltaVMs;
            set { if (value.HasValue) DeltaVMs = value.Value; }
        }
    }
}