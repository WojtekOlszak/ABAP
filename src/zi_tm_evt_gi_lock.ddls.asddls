@EndUserText.label: 'TM goods issue posting guard'
@AccessControl.authorizationCheck: #NOT_REQUIRED
define root view entity ZI_TM_EVT_GI_LOCK
  as select from ztm_evt_gi_lock
{
  key document_kind     as DocumentKind,
  key document_id       as DocumentID,
  key warehouse         as Warehouse,
      owner_run_uuid    as OwnerRunUUID,
      owner_document_uuid as OwnerDocumentUUID,
      attempt_uuid      as AttemptUUID,
      attempt_count     as AttemptCount,
      processing_status as ProcessingStatus,
      gi_status         as GIStatus,
      last_http_status  as LastHTTPStatus,
      claimed_at        as ClaimedAt,
      last_checked_at   as LastCheckedAt,

      @Semantics.user.createdBy: true
      created_by        as CreatedBy,

      @Semantics.systemDateTime.createdAt: true
      created_at        as CreatedAt,

      @Semantics.user.lastChangedBy: true
      last_changed_by   as LastChangedBy,

      @Semantics.systemDateTime.lastChangedAt: true
      last_changed_at   as LastChangedAt,

      @Semantics.systemDateTime.localInstanceLastChangedAt: true
      local_last_changed_at as LocalLastChangedAt
}
