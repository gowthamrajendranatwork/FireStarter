using Api.Notes;
using Microsoft.EntityFrameworkCore;

namespace Api.Data;

public class AppDbContext(DbContextOptions<AppDbContext> options) : DbContext(options)
{
    public DbSet<Note> Notes => Set<Note>();

    protected override void OnModelCreating(ModelBuilder modelBuilder)
    {
        modelBuilder.Entity<Note>(e =>
        {
            e.ToTable("notes");
            e.Property(n => n.Id).HasColumnName("id");
            e.Property(n => n.OwnerId).HasColumnName("owner_id").HasMaxLength(200);
            e.Property(n => n.Title).HasColumnName("title").HasMaxLength(Note.MaxTitle);
            e.Property(n => n.Body).HasColumnName("body").HasMaxLength(Note.MaxBody);
            e.Property(n => n.CreatedAt).HasColumnName("created_at");
            e.HasIndex(n => new { n.OwnerId, n.CreatedAt });
        });
    }
}
