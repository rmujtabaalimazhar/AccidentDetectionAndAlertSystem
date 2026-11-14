using System;
using System.ComponentModel.DataAnnotations;
using System.ComponentModel.DataAnnotations.Schema;
using System.Text.Json.Serialization;

namespace Accident_Detection_Backend.Models
{
    [Table("AccidentLocationHistory")]
    public class AccidentLocationHistory
    {
        [Key]
        [DatabaseGenerated(DatabaseGeneratedOption.Identity)]
        public int Id { get; set; }

        [Required]
        public int Accident_Id { get; set; }

        [Required]
        [StringLength(255)]
        public string Location { get; set; } = string.Empty;

        public bool IsManual { get; set; } = false;

        [StringLength(100)]
        public string? ChangedBy { get; set; }

        [Column("ChangedAt")]
        public DateTime ChangedAt { get; set; } = DateTime.UtcNow;

        // Navigation Property
        [ForeignKey("Accident_Id")]
        [JsonIgnore]
        public virtual Accident? Accident { get; set; }
    }
}
