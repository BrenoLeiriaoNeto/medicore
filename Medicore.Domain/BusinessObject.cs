using Medicore.Domain.Interfaces;

namespace Medicore.Domain;

public abstract class BusinessObject : IBusinessObject
{
    public Guid Id { get; set; } = Guid.NewGuid();
    public DateTime CreatedAt { get; set; }
    public Guid CreatedById { get; set; }
    public DateTime? ModifiedAt { get; set; }
    public Guid? ModifiedById { get; set; }
    public DateTime? DeletedAt { get; set; }
    public Guid? DeletedById { get; set; }
    
    public void MarkUpdated(Guid modifiedById)
    {
        ModifiedAt = TimeProvider.System.GetUtcNow().UtcDateTime;
        ModifiedById = modifiedById;
    }

    public void MarkDeleted(Guid deletedById)
    {
        DeletedAt = TimeProvider.System.GetUtcNow().UtcDateTime;
        DeletedById = deletedById;
    }
    
    public void MarkCreated(Guid createdById)
    {
        CreatedAt = TimeProvider.System.GetUtcNow().UtcDateTime;
        CreatedById = createdById;
    }
}