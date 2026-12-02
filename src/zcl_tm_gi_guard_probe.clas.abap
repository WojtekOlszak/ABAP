CLASS zcl_tm_gi_guard_probe DEFINITION PUBLIC FINAL CREATE PUBLIC.
  PUBLIC SECTION.
    INTERFACES if_oo_adt_classrun.
  PRIVATE SECTION.
    CONSTANTS co_fo_uuid TYPE ztm_evt_run-freight_order_uuid
      VALUE '42010AEF822F1FD1BA986236031848F3'.
    CONSTANTS co_delivery TYPE ztm_evt_doc-outbound_delivery VALUE '0080000050'.
    CONSTANTS co_wrong_delivery TYPE ztm_evt_doc-outbound_delivery VALUE '0000000001'.
    TYPES BEGIN OF ty_case.
    TYPES name TYPE string.
    TYPES expected_accept TYPE abap_bool.
    TYPES expected_message TYPE string.
    TYPES END OF ty_case.
    TYPES tt_cases TYPE STANDARD TABLE OF ty_case WITH EMPTY KEY.
    TYPES BEGIN OF ty_result.
    TYPES case_name TYPE string.
    TYPES passed TYPE abap_bool.
    TYPES create_accepted TYPE abap_bool.
    TYPES buffered_read_verified TYPE abap_bool.
    TYPES simulation_attempted TYPE abap_bool.
    TYPES simulation_accepted TYPE abap_bool.
    TYPES expected_rejection_verified TYPE abap_bool.
    TYPES rollback_completed TYPE abap_bool.
    TYPES details TYPE string_table.
    TYPES END OF ty_result.
    METHODS run_case
      IMPORTING iv_run_uuid TYPE ztm_evt_run-run_uuid is_case TYPE ty_case
      RETURNING VALUE(rs_result) TYPE ty_result.
    METHODS get_messages
      IMPORTING it_reported TYPE ANY TABLE
      RETURNING VALUE(rt_messages) TYPE string_table.
ENDCLASS.

CLASS zcl_tm_gi_guard_probe IMPLEMENTATION.
  METHOD if_oo_adt_classrun~main.
    DATA selected_run_uuid TYPE ztm_evt_run-run_uuid.
    DATA failed_cases TYPE i.
    DATA executed_cases TYPE i.
    ROLLBACK ENTITIES.
    TRY.
        DATA(runtime_user) = cl_abap_context_info=>get_user_technical_name( ).
        DATA(enabled) = zcl_tm_evt_user_access=>is_current_user_enabled( ).
        out->write( |Runtime user: { runtime_user }; client: { sy-mandt }; AUTO_EVENTS enabled: { enabled }.| ).
        out->write( 'This probe simulates early save and rolls back every case. No HTTP request is sent.' ).
        SELECT FROM ztm_evt_run FIELDS run_uuid, requested_at
          WHERE freight_order_uuid = @co_fo_uuid AND origin_user = @runtime_user
            AND current_step = 'GOODS_ISSUE' AND processing_status = 'W'
          INTO TABLE @DATA(candidates).
        SORT candidates BY requested_at DESCENDING.
        IF candidates IS INITIAL.
          out->write( 'INCOMPLETE: No saved GOODS_ISSUE / W run of this user was found for the test freight order.' ).
          RETURN.
        ENDIF.
        selected_run_uuid = candidates[ 1 ]-run_uuid.
        out->write( |Selected RunUUID: { selected_run_uuid }; delivery: { co_delivery }.| ).
        SELECT SINGLE * FROM ztm_evt_run
          WHERE run_uuid = @selected_run_uuid INTO @DATA(before_run).
        IF before_run-source_event_at IS INITIAL.
          out->write( 'INCOMPLETE: The selected saved run has no SourceEventAt.' ).
          RETURN.
        ENDIF.
        SELECT * FROM ztm_evt_doc WHERE run_uuid = @selected_run_uuid
          INTO TABLE @DATA(before_documents).
        SORT before_documents BY document_uuid.
        SELECT * FROM ztm_evt_gi_lock
          WHERE document_id = @co_delivery OR document_id = @co_wrong_delivery
          INTO TABLE @DATA(before_guards).
        IF before_guards IS NOT INITIAL.
          out->write( 'INCOMPLETE: A saved guard already exists for a probe key. Existing guards must remain intact.' ).
          RETURN.
        ENDIF.

        DATA cases TYPE tt_cases.
        IF enabled = abap_true.
          DATA(classification) = zcl_tm_dlv_classifier=>classify_delivery( CONV string( co_delivery ) ).
          IF classification-verified_im_delivery <> abap_true
             OR ( classification-gi_status <> 'A' AND classification-gi_status <> 'B' ).
            out->write( 'INCOMPLETE: This probe requires a verified IM delivery with current incomplete GI A/B.' ).
            RETURN.
          ENDIF.
          cases = VALUE #(
            ( name = 'VALID_FREE' expected_accept = abap_true )
            ( name = 'VALID_CLAIM' expected_accept = abap_true )
            ( name = 'UNSAVED_OWNER' expected_message = 'The guard must belong to a saved source-completed run' )
            ( name = 'MISSING_DOCUMENT' expected_message = 'The owning processing document could not be read' )
            ( name = 'WRONG_DELIVERY' expected_message = 'DocumentID must equal the normalized ERP delivery' )
            ( name = 'ERP_WITH_WAREHOUSE' expected_message = 'This implementation step permits ERP delivery guards only' )
            ( name = 'WAREHOUSE_GUARD' expected_message = 'This implementation step permits ERP delivery guards only' )
            ( name = 'BAD_STATE' expected_message = 'The posting guard processing status is unsupported' )
            ( name = 'FREE_WITH_ATTEMPT' expected_message = 'An unclaimed or initially already-completed guard' )
            ( name = 'CLAIM_WITHOUT_UUID' expected_message = 'A new claim requires a new AttemptUUID' )
            ( name = 'CLAIM_WRONG_COUNT' expected_message = 'A new claim requires a new AttemptUUID' )
            ( name = 'CLAIM_WRONG_GI' expected_message = 'A new claim requires a verified IM delivery' )
            ( name = 'FALSE_SUCCESS' expected_message = 'Successful completion requires current native GI status C' )
            ( name = 'BUFFERED_CLAIM_TO_WAIT' expected_message = 'A new guard starts free, claimed or as verified' ) ).
        ELSE.
          cases = VALUE #( ( name = 'SWITCH_OFF_CREATE'
            expected_message = 'Automatic TM processing is disabled' ) ).
        ENDIF.

        LOOP AT cases INTO DATA(probe_case).
          DATA(result) = run_case( iv_run_uuid = selected_run_uuid is_case = probe_case ).
          executed_cases += 1.
          out->write( data = result name = probe_case-name ).
          IF result-passed = abap_true.
            out->write( |PASS: { probe_case-name }.| ).
          ELSE.
            failed_cases += 1.
            out->write( |FAIL: { probe_case-name }.| ).
          ENDIF.
        ENDLOOP.
      CATCH cx_root INTO DATA(error).
        failed_cases += 1.
        out->write( |Probe aborted: { error->get_text( ) }| ).
    ENDTRY.
    ROLLBACK ENTITIES.
    IF selected_run_uuid IS NOT INITIAL.
      SELECT SINGLE * FROM ztm_evt_run
        WHERE run_uuid = @selected_run_uuid INTO @DATA(after_run).
      SELECT * FROM ztm_evt_doc WHERE run_uuid = @selected_run_uuid
        INTO TABLE @DATA(after_documents).
      SORT after_documents BY document_uuid.
      SELECT * FROM ztm_evt_gi_lock
        WHERE document_id = @co_delivery OR document_id = @co_wrong_delivery
        INTO TABLE @DATA(after_guards).
      DATA(database_unchanged) = xsdbool(
        before_run = after_run AND before_documents = after_documents
        AND before_guards = after_guards ).
      out->write( |DATABASE_UNCHANGED: { database_unchanged }.| ).
      IF database_unchanged <> abap_true.
        failed_cases += 1.
      ENDIF.
    ENDIF.
    out->write( |Probe completed; executed cases: { executed_cases }; failed cases: { failed_cases }.| ).
    out->write( 'The probe creates no persistent document, guard, event or event log and performs no goods issue.' ).
    IF enabled <> abap_true.
      out->write( 'Only switch-OFF create rejection was tested. Repeat with the current user enabled for identity and claim tests.' ).
    ENDIF.
  ENDMETHOD.

  METHOD run_case.
    rs_result-case_name = is_case-name.
    ROLLBACK ENTITIES.
    TRY.
        DATA guard TYPE zi_tm_evt_gi_lock.
        guard-DocumentKind = 'D'.
        guard-DocumentID = co_delivery.
        guard-OwnerRunUUID = iv_run_uuid.
        guard-ProcessingStatus = 'F'.
        guard-LastCheckedAt = utclong_current( ).
        IF is_case-name = 'SWITCH_OFF_CREATE'.
          guard-OwnerDocumentUUID = cl_system_uuid=>create_uuid_x16_static( ).
        ELSE.
          DATA(plan) = zcl_tm_evt_doc_planner=>prepare_for_run( iv_run_uuid ).
          READ TABLE plan-documents INTO DATA(document) WITH KEY outbound_delivery = co_delivery.
          IF sy-subrc <> 0 OR document-processing_status <> 'N'
             OR ( document-gi_status <> 'A' AND document-gi_status <> 'B' ).
            RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
              iv_detail = 'The probe requires a new IM document for the fixture delivery with incomplete GI A/B.' ).
          ENDIF.
          guard-OwnerDocumentUUID = document-document_uuid.
          guard-GIStatus = document-gi_status.
        ENDIF.
        IF is_case-name = 'VALID_CLAIM' OR is_case-name = 'CLAIM_WITHOUT_UUID'
           OR is_case-name = 'CLAIM_WRONG_COUNT' OR is_case-name = 'CLAIM_WRONG_GI'
           OR is_case-name = 'BUFFERED_CLAIM_TO_WAIT'.
          guard-ProcessingStatus = 'P'.
          guard-AttemptUUID = cl_system_uuid=>create_uuid_x16_static( ).
          guard-AttemptCount = 1.
          guard-ClaimedAt = utclong_current( ).
          guard-LastCheckedAt = guard-ClaimedAt.
        ENDIF.
        CASE is_case-name.
          WHEN 'UNSAVED_OWNER'.
            guard-OwnerRunUUID = cl_system_uuid=>create_uuid_x16_static( ).
          WHEN 'MISSING_DOCUMENT'.
            guard-OwnerDocumentUUID = cl_system_uuid=>create_uuid_x16_static( ).
          WHEN 'WRONG_DELIVERY'.
            guard-DocumentID = co_wrong_delivery.
          WHEN 'ERP_WITH_WAREHOUSE'.
            guard-Warehouse = 'ZZZZ'.
          WHEN 'WAREHOUSE_GUARD'.
            guard-DocumentKind = 'W'.
            guard-Warehouse = 'ZZZZ'.
          WHEN 'BAD_STATE'.
            guard-ProcessingStatus = 'Z'.
          WHEN 'FREE_WITH_ATTEMPT'.
            guard-AttemptUUID = cl_system_uuid=>create_uuid_x16_static( ).
            guard-AttemptCount = 1.
            guard-ClaimedAt = guard-LastCheckedAt.
          WHEN 'CLAIM_WITHOUT_UUID'.
            CLEAR guard-AttemptUUID.
          WHEN 'CLAIM_WRONG_COUNT'.
            guard-AttemptCount = 2.
          WHEN 'CLAIM_WRONG_GI'.
            guard-GIStatus = 'C'.
          WHEN 'FALSE_SUCCESS'.
            guard-ProcessingStatus = 'S'.
            guard-GIStatus = 'C'.
            MODIFY ENTITIES OF zi_tm_evt_run
              ENTITY Document UPDATE FIELDS ( ProcessingStatus GIStatus )
              WITH VALUE #( ( DocumentUUID = document-document_uuid ProcessingStatus = 'S' GIStatus = 'C' ) )
              FAILED DATA(document_failed) REPORTED DATA(document_reported).
            IF document_failed IS NOT INITIAL.
              RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
                iv_detail = 'The false-success fixture document could not be buffered.' ).
            ENDIF.
        ENDCASE.

        MODIFY ENTITIES OF zi_tm_evt_gi_lock
          ENTITY PostingGuard CREATE
          FIELDS ( DocumentKind DocumentID Warehouse OwnerRunUUID OwnerDocumentUUID
                   AttemptUUID AttemptCount ProcessingStatus GIStatus LastHTTPStatus ClaimedAt LastCheckedAt )
          WITH VALUE #( ( %cid = 'GUARD_PROBE' DocumentKind = guard-DocumentKind
            DocumentID = guard-DocumentID Warehouse = guard-Warehouse
            OwnerRunUUID = guard-OwnerRunUUID OwnerDocumentUUID = guard-OwnerDocumentUUID
            AttemptUUID = guard-AttemptUUID AttemptCount = guard-AttemptCount
            ProcessingStatus = guard-ProcessingStatus GIStatus = guard-GIStatus
            LastHTTPStatus = guard-LastHTTPStatus ClaimedAt = guard-ClaimedAt LastCheckedAt = guard-LastCheckedAt ) )
          MAPPED DATA(mapped) FAILED DATA(create_failed) REPORTED DATA(create_reported).
        DATA(messages) = get_messages( create_reported-postingguard ).
        APPEND LINES OF messages TO rs_result-details.
        rs_result-create_accepted = xsdbool(
          create_failed IS INITIAL AND lines( mapped-postingguard ) = 1 ).
        IF is_case-name = 'SWITCH_OFF_CREATE'.
          DATA(rejection_found) = abap_false.
          LOOP AT rs_result-details INTO DATA(detail).
            IF detail CS is_case-expected_message.
              rejection_found = abap_true.
            ENDIF.
          ENDLOOP.
          rs_result-expected_rejection_verified = xsdbool(
            create_failed-postingguard IS NOT INITIAL AND mapped-postingguard IS INITIAL
            AND rejection_found = abap_true ).
          rs_result-passed = rs_result-expected_rejection_verified.
        ELSEIF rs_result-create_accepted <> abap_true.
          APPEND 'Create was unexpectedly rejected before the on-save validation test.' TO rs_result-details.
        ELSE.
          IF is_case-name = 'BUFFERED_CLAIM_TO_WAIT'.
            guard-ProcessingStatus = 'W'.
            MODIFY ENTITIES OF zi_tm_evt_gi_lock
              ENTITY PostingGuard UPDATE FIELDS ( ProcessingStatus )
              WITH VALUE #( ( DocumentKind = guard-DocumentKind DocumentID = guard-DocumentID
                Warehouse = guard-Warehouse ProcessingStatus = guard-ProcessingStatus ) )
              FAILED DATA(update_failed) REPORTED DATA(update_reported).
            IF update_failed IS NOT INITIAL.
              RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
                iv_detail = 'The buffered-only claim advancement could not be requested.' ).
            ENDIF.
          ENDIF.
          READ ENTITIES OF zi_tm_evt_gi_lock
            ENTITY PostingGuard ALL FIELDS
            WITH VALUE #( ( DocumentKind = guard-DocumentKind DocumentID = guard-DocumentID Warehouse = guard-Warehouse ) )
            RESULT DATA(guards) FAILED DATA(read_failed) REPORTED DATA(read_reported).
          IF read_failed IS INITIAL AND lines( guards ) = 1.
            DATA(buffered) = guards[ 1 ].
            rs_result-buffered_read_verified = xsdbool(
              buffered-DocumentKind = guard-DocumentKind AND buffered-DocumentID = guard-DocumentID
              AND buffered-Warehouse = guard-Warehouse AND buffered-OwnerRunUUID = guard-OwnerRunUUID
              AND buffered-OwnerDocumentUUID = guard-OwnerDocumentUUID
              AND buffered-AttemptUUID = guard-AttemptUUID AND buffered-AttemptCount = guard-AttemptCount
              AND buffered-ProcessingStatus = guard-ProcessingStatus AND buffered-GIStatus = guard-GIStatus
              AND buffered-ClaimedAt = guard-ClaimedAt AND buffered-LastCheckedAt = guard-LastCheckedAt ).
          ENDIF.
          rs_result-simulation_attempted = abap_true.
          COMMIT ENTITIES IN SIMULATION MODE
            RESPONSE OF zi_tm_evt_gi_lock FAILED DATA(save_failed) REPORTED DATA(save_reported)
            RESPONSE OF zi_tm_evt_run FAILED DATA(run_save_failed) REPORTED DATA(run_save_reported).
          DATA(save_subrc) = sy-subrc.
          rs_result-simulation_accepted = xsdbool(
            save_subrc = 0 AND save_failed IS INITIAL AND run_save_failed IS INITIAL ).
          messages = get_messages( save_reported-postingguard ).
          APPEND LINES OF messages TO rs_result-details.
          messages = get_messages( run_save_reported-run ).
          APPEND LINES OF messages TO rs_result-details.
          messages = get_messages( run_save_reported-document ).
          APPEND LINES OF messages TO rs_result-details.
          IF is_case-expected_accept = abap_true.
            rs_result-passed = xsdbool( rs_result-simulation_accepted = abap_true
              AND rs_result-buffered_read_verified = abap_true ).
          ELSE.
            CLEAR rejection_found.
            LOOP AT rs_result-details INTO detail.
              IF detail CS is_case-expected_message.
                rejection_found = abap_true.
              ENDIF.
            ENDLOOP.
            rs_result-expected_rejection_verified = xsdbool(
              save_subrc = 4 AND save_failed-postingguard IS NOT INITIAL
              AND run_save_failed IS INITIAL AND rejection_found = abap_true ).
            rs_result-passed = xsdbool( rs_result-expected_rejection_verified = abap_true
              AND rs_result-buffered_read_verified = abap_true ).
          ENDIF.
          APPEND |Early-save simulation returned SY-SUBRC={ save_subrc }.| TO rs_result-details.
        ENDIF.
      CATCH cx_root INTO DATA(error).
        rs_result-passed = abap_false.
        APPEND |Probe case failed: { error->get_text( ) }| TO rs_result-details.
    ENDTRY.
    ROLLBACK ENTITIES.
    rs_result-rollback_completed = abap_true.
  ENDMETHOD.

  METHOD get_messages.
    FIELD-SYMBOLS <message> TYPE REF TO if_abap_behv_message.
    LOOP AT it_reported ASSIGNING FIELD-SYMBOL(<entry>).
      UNASSIGN <message>.
      ASSIGN COMPONENT '%MSG' OF STRUCTURE <entry> TO <message>.
      IF sy-subrc = 0 AND <message> IS BOUND.
        APPEND <message>->if_message~get_text( ) TO rt_messages.
      ENDIF.
    ENDLOOP.
  ENDMETHOD.
ENDCLASS.

