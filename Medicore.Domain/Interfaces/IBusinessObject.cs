namespace Medicore.Domain.Interfaces;

public interface IBusinessObject
{
    Guid Id { get; set; }

    DateTime CreatedAt { get; set; }

    Guid CreatedById { get; set; }

    DateTime? ModifiedAt { get; set; }

    Guid? ModifiedById { get; set; }

    DateTime? DeletedAt { get; set; }

    Guid? DeletedById { get; set; }
}