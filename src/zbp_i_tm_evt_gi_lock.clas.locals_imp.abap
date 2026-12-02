"Paste into Local Types of ZBP_I_TM_EVT_GI_LOCK.
CLASS lhc_postingguard DEFINITION INHERITING FROM cl_abap_behavior_handler.
  PRIVATE SECTION.
    TYPES BEGIN OF ty_access.
    TYPES user_name TYPE ztm_evt_user_name.
    TYPES enabled TYPE abap_bool.
    TYPES detail TYPE string.
    TYPES END OF ty_access.
    METHODS get_global_authorizations FOR GLOBAL AUTHORIZATION
      IMPORTING REQUEST requested_authorizations FOR PostingGuard
      RESULT result.
    METHODS validate_guard_identity FOR VALIDATE ON SAVE
      IMPORTING keys FOR PostingGuard~ValidateGuardIdentity.
    METHODS get_current_access RETURNING VALUE(rs_access) TYPE ty_access.
    METHODS check_guard
      IMPORTING is_guard TYPE zi_tm_evt_gi_lock
                iv_user_name TYPE ztm_evt_user_name
      RETURNING VALUE(rv_detail) TYPE string.
ENDCLASS.

CLASS lhc_postingguard IMPLEMENTATION.
  METHOD get_global_authorizations.
    DATA(access) = get_current_access( ).
    DATA(permission) = if_abap_behv=>auth-unauthorized.
    IF access-enabled = abap_true.
      permission = if_abap_behv=>auth-allowed.
    ELSE.
      APPEND VALUE #( %msg = new_message_with_text(
        severity = if_abap_behv_message=>severity-error text = access-detail ) ) TO reported-postingguard.
    ENDIF.
    result = VALUE #(
      %create = permission
      %update = permission ).
  ENDMETHOD.

  METHOD get_current_access.
    TRY.
        DATA(runtime_user) = cl_abap_context_info=>get_user_technical_name( ).
        IF runtime_user IS INITIAL OR strlen( runtime_user ) > 12.
          rs_access-detail = 'The runtime user is missing or exceeds the supported user name length.'.
          RETURN.
        ENDIF.
        rs_access-user_name = runtime_user.
        rs_access-enabled = zcl_tm_evt_user_access=>is_current_user_enabled( ).
        IF rs_access-enabled <> abap_true.
          rs_access-detail = |Automatic TM processing is disabled for user { runtime_user }.|.
        ENDIF.
      CATCH cx_root INTO DATA(error).
        rs_access-detail = |Posting guard switch check failed: { error->get_text( ) }|.
    ENDTRY.
  ENDMETHOD.

  METHOD validate_guard_identity.
    DATA(access) = get_current_access( ).
    READ ENTITIES OF zi_tm_evt_gi_lock IN LOCAL MODE
      ENTITY PostingGuard ALL FIELDS
      WITH CORRESPONDING #( keys )
      RESULT DATA(guards) FAILED DATA(read_failed) REPORTED DATA(read_reported).
    LOOP AT keys INTO DATA(key).
      DATA detail TYPE string.
      CLEAR detail.
      READ TABLE guards INTO DATA(guard) WITH TABLE KEY id COMPONENTS
        DocumentKind = key-DocumentKind DocumentID = key-DocumentID Warehouse = key-Warehouse.
      IF access-enabled <> abap_true.
        detail = access-detail.
      ELSEIF sy-subrc <> 0.
        detail = 'The posting guard could not be read for validation.'.
      ELSE.
        detail = check_guard( is_guard = CORRESPONDING #( guard ) iv_user_name = access-user_name ).
      ENDIF.
      IF detail IS NOT INITIAL.
        APPEND VALUE #( %tky = key-%tky ) TO failed-postingguard.
        APPEND VALUE #( %tky = key-%tky %msg = new_message_with_text(
          severity = if_abap_behv_message=>severity-error text = detail ) ) TO reported-postingguard.
      ENDIF.
    ENDLOOP.
  ENDMETHOD.

  METHOD check_guard.
    TRY.
        IF is_guard-DocumentKind <> 'D' OR is_guard-Warehouse IS NOT INITIAL.
          rv_detail = 'This implementation step permits ERP delivery guards only; warehouse guard validation is not enabled yet.'.
          RETURN.
        ENDIF.
        IF is_guard-OwnerRunUUID IS INITIAL OR is_guard-OwnerDocumentUUID IS INITIAL
           OR is_guard-LastCheckedAt IS INITIAL OR is_guard-AttemptCount < 0.
          rv_detail = 'OwnerRunUUID, OwnerDocumentUUID and LastCheckedAt are required; AttemptCount must not be negative.'.
          RETURN.
        ENDIF.
        IF is_guard-LastHTTPStatus <> 0
           AND ( is_guard-LastHTTPStatus < 100 OR is_guard-LastHTTPStatus > 599 ).
          rv_detail = 'LastHTTPStatus must be zero or a valid HTTP status code.'.
          RETURN.
        ENDIF.
        SELECT SINGLE FROM ztm_evt_run
          FIELDS freight_order_uuid, origin_user, requested_at, source_event_at, current_step, processing_status
          WHERE run_uuid = @is_guard-OwnerRunUUID INTO @DATA(owner_run).
        IF sy-subrc <> 0 OR owner_run-origin_user <> iv_user_name
           OR owner_run-freight_order_uuid IS INITIAL
           OR owner_run-requested_at IS INITIAL OR owner_run-source_event_at IS INITIAL.
          rv_detail = 'The guard must belong to a saved source-completed run of the verified runtime user.'.
          RETURN.
        ENDIF.
        READ ENTITIES OF zi_tm_evt_run
          ENTITY Document ALL FIELDS
          WITH VALUE #( ( DocumentUUID = is_guard-OwnerDocumentUUID ) )
          RESULT DATA(documents) FAILED DATA(document_failed) REPORTED DATA(document_reported).
        IF document_failed IS NOT INITIAL OR lines( documents ) <> 1.
          rv_detail = 'The owning processing document could not be read.'.
          RETURN.
        ENDIF.
        DATA(document) = documents[ 1 ].
        IF document-RunUUID <> is_guard-OwnerRunUUID OR document-DocumentRole <> 'I'
           OR document-WarehouseDocUUID IS NOT INITIAL OR document-WarehouseOrder IS NOT INITIAL
           OR document-Warehouse IS NOT INITIAL.
          rv_detail = 'The owning document must be an IM document of the same run without a warehouse assignment.'.
          RETURN.
        ENDIF.
        DATA normalized_id TYPE ztm_evt_doc-outbound_delivery.
        normalized_id = zcl_tm_im_pgi_http=>normalize_delivery_id( CONV string( document-OutboundDelivery ) ).
        DATA expected_key TYPE ztm_evt_gi_lock-document_id.
        expected_key = normalized_id.
        IF document-OutboundDelivery <> normalized_id OR is_guard-DocumentID <> expected_key.
          rv_detail = 'DocumentID must equal the normalized ERP delivery of the owning processing document.'.
          RETURN.
        ENDIF.
        CASE is_guard-ProcessingStatus.
          WHEN 'F' OR 'P' OR 'W' OR 'S' OR 'E' OR 'U'.
          WHEN OTHERS.
            rv_detail = 'The posting guard processing status is unsupported.'.
            RETURN.
        ENDCASE.

        SELECT SINGLE * FROM ztm_evt_gi_lock
          WHERE document_kind = @is_guard-DocumentKind AND document_id = @is_guard-DocumentID
            AND warehouse = @is_guard-Warehouse INTO @DATA(previous).
        DATA(previous_exists) = xsdbool( sy-subrc = 0 ).
        DATA(new_attempt) = xsdbool( is_guard-ProcessingStatus = 'P'
          AND ( previous_exists = abap_false OR previous-processing_status <> 'P'
                OR previous-attempt_uuid <> is_guard-AttemptUUID ) ).
        IF new_attempt = abap_true.
          IF previous_exists = abap_true
             AND previous-processing_status <> 'F' AND previous-processing_status <> 'S'
             AND previous-processing_status <> 'E'.
            rv_detail = 'An active, waiting or unknown posting attempt cannot be replaced by another claim.'.
            RETURN.
          ENDIF.
          IF previous_exists = abap_true AND previous-processing_status <> 'F'
             AND previous-owner_run_uuid = is_guard-OwnerRunUUID.
            rv_detail = 'A closed posting attempt requires a new Ready run before a new claim.'.
            RETURN.
          ENDIF.
          DATA(expected_count) = COND i( WHEN previous_exists = abap_true THEN previous-attempt_count + 1 ELSE 1 ).
          IF is_guard-AttemptUUID IS INITIAL OR is_guard-AttemptUUID = previous-attempt_uuid
             OR is_guard-AttemptCount <> expected_count OR is_guard-ClaimedAt IS INITIAL
             OR is_guard-ClaimedAt < owner_run-requested_at.
            rv_detail = 'A new claim requires a new AttemptUUID, the next attempt counter and a valid claim timestamp.'.
            RETURN.
          ENDIF.
          IF ( owner_run-current_step <> 'GOODS_ISSUE' AND owner_run-current_step <> 'GI_PLANNED'
               AND owner_run-current_step <> 'GI_ACTIVE' )
             OR ( owner_run-processing_status <> 'W' AND owner_run-processing_status <> 'P' ).
            rv_detail = 'A new posting claim requires a run waiting or processing in the goods issue phase.'.
            RETURN.
          ENDIF.
          IF document-ProcessingStatus <> 'N' AND document-ProcessingStatus <> 'P'.
            rv_detail = 'A new claim requires a new or processing IM document.'.
            RETURN.
          ENDIF.
          DATA(references) = zcl_tm_fo_dlv_resolver=>resolve( owner_run-freight_order_uuid ).
          IF references-reference_coverage_complete <> abap_true
             OR NOT line_exists( references-deliveries[ table_line = normalized_id ] ).
            rv_detail = 'The requested delivery is not assigned to the current freight order references.'.
            RETURN.
          ENDIF.
          DATA(classification) = zcl_tm_dlv_classifier=>classify_delivery( CONV string( normalized_id ) ).
          IF classification-verified_im_delivery <> abap_true
             OR ( classification-gi_status <> 'A' AND classification-gi_status <> 'B' )
             OR is_guard-GIStatus <> classification-gi_status.
            rv_detail = 'A new claim requires a verified IM delivery with matching current incomplete GI status.'.
            RETURN.
          ENDIF.
        ELSEIF previous_exists = abap_true.
          IF is_guard-AttemptUUID <> previous-attempt_uuid
             OR is_guard-AttemptCount <> previous-attempt_count OR is_guard-ClaimedAt <> previous-claimed_at.
            rv_detail = 'Existing attempt identity, counter and claim timestamp must be preserved.'.
            RETURN.
          ENDIF.
          IF is_guard-ProcessingStatus <> 'S'
             AND ( is_guard-OwnerRunUUID <> previous-owner_run_uuid
                   OR is_guard-OwnerDocumentUUID <> previous-owner_document_uuid ).
            rv_detail = 'An existing attempt cannot be transferred to another owner without verified completion.'.
            RETURN.
          ENDIF.
          DATA transition_allowed TYPE abap_bool.
          CASE previous-processing_status.
            WHEN 'F'.
              transition_allowed = xsdbool( is_guard-ProcessingStatus = 'F' OR is_guard-ProcessingStatus = 'S' ).
            WHEN 'P'.
              transition_allowed = xsdbool( is_guard-ProcessingStatus <> 'F' ).
            WHEN 'W'.
              transition_allowed = xsdbool( is_guard-ProcessingStatus = 'W' OR is_guard-ProcessingStatus = 'E'
                OR is_guard-ProcessingStatus = 'U' OR is_guard-ProcessingStatus = 'S' ).
            WHEN 'U'.
              transition_allowed = xsdbool( is_guard-ProcessingStatus = 'U' OR is_guard-ProcessingStatus = 'S' ).
            WHEN 'S'.
              transition_allowed = xsdbool( is_guard-ProcessingStatus = 'S' ).
            WHEN 'E'.
              transition_allowed = xsdbool( is_guard-ProcessingStatus = 'E' OR is_guard-ProcessingStatus = 'S' ).
          ENDCASE.
          IF transition_allowed <> abap_true.
            rv_detail = 'The requested posting guard state transition is not permitted.'.
            RETURN.
          ENDIF.
        ELSEIF is_guard-ProcessingStatus <> 'F' AND is_guard-ProcessingStatus <> 'S'.
          rv_detail = 'A new guard starts free, claimed or as verified already-completed GI.'.
          RETURN.
        ENDIF.

        IF is_guard-ProcessingStatus = 'F'
           OR ( is_guard-ProcessingStatus = 'S' AND is_guard-AttemptUUID IS INITIAL ).
          IF is_guard-AttemptUUID IS NOT INITIAL OR is_guard-AttemptCount <> 0 OR is_guard-ClaimedAt IS NOT INITIAL.
            rv_detail = 'An unclaimed or initially already-completed guard must not contain a posting attempt.'.
            RETURN.
          ENDIF.
        ELSEIF is_guard-AttemptUUID IS INITIAL OR is_guard-AttemptCount < 1 OR is_guard-ClaimedAt IS INITIAL.
          rv_detail = 'A processing or completed posting attempt requires its preserved attempt identity.'.
          RETURN.
        ENDIF.
        IF is_guard-ProcessingStatus = 'S'.
          DATA(current_gi) = zcl_tm_im_pgi_http=>read_gi_status( CONV string( normalized_id ) ).
          IF current_gi <> 'C' OR is_guard-GIStatus <> 'C'
             OR document-GIStatus <> 'C' OR document-ProcessingStatus <> 'S'.
            rv_detail = 'Successful completion requires current native GI status C and a successful processing document.'.
            RETURN.
          ENDIF.
        ELSEIF is_guard-ProcessingStatus = 'E'.
          current_gi = zcl_tm_im_pgi_http=>read_gi_status( CONV string( normalized_id ) ).
          IF current_gi = 'C' OR document-ProcessingStatus <> 'E'
             OR is_guard-GIStatus <> current_gi OR document-GIStatus <> current_gi.
            rv_detail = 'A rejected attempt requires a matching error document and current GI that is not completed.'.
            RETURN.
          ENDIF.
        ENDIF.
      CATCH cx_root INTO DATA(error).
        rv_detail = |Posting guard validation failed: { error->get_text( ) }|.
    ENDTRY.
  ENDMETHOD.
ENDCLASS.

