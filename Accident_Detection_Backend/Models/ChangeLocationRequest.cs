using System.ComponentModel.DataAnnotations;

namespace Accident_Detection_Backend.Models
{
    public class ChangeLocationRequest
    {
        [Required]
        public int AccidentId { get; set; }

        public int? Accident_Id
        {
            get => AccidentId;
            set { if (value.HasValue && value.Value > 0) AccidentId = value.Value; }
        }

        [Required]
        [Range(-90.0, 90.0)]
        public double Latitude { get; set; }

        [Required]
        [Range(-180.0, 180.0)]
        public double Longitude { get; set; }

        /// <summary>
        /// Role or identifier of the person confirming the change (e.g., "Victim", "Rescue (Unit 1)", "Guardian")
        /// </summary>
        public string? ChangedBy { get; set; }

        /// <summary>
        /// Role of the changer ("victim", "rescue", "guardian", "admin")
        /// </summary>
        public string? Role { get; set; }

        /// <summary>
        /// Optional notes / reason for manual location update
        /// </summary>
        public string? Notes { get; set; }
    }
}
