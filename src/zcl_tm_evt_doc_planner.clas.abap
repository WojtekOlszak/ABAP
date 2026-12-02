CLASS zcl_tm_evt_doc_planner DEFINITION PUBLIC FINAL CREATE PUBLIC.
  PUBLIC SECTION.
    INTERFACES if_oo_adt_classrun.
    TYPES BEGIN OF ty_document.
    TYPES document_uuid TYPE ztm_evt_doc-document_uuid.
    TYPES outbound_delivery TYPE ztm_evt_doc-outbound_delivery.
    TYPES document_role TYPE ztm_evt_doc-document_role.
    TYPES processing_status TYPE ztm_evt_doc-processing_status.
    TYPES gi_status TYPE ztm_evt_doc-gi_status.
    TYPES picking_status TYPE ztm_evt_doc-picking_status.
    TYPES END OF ty_document.
    TYPES tt_documents TYPE STANDARD TABLE OF ty_document WITH EMPTY KEY.
    TYPES BEGIN OF ty_result.
    TYPES run_uuid TYPE ztm_evt_run-run_uuid.
    TYPES created_count TYPE i.
    TYPES reused_count TYPE i.
    TYPES documents TYPE tt_documents.
    TYPES messages TYPE string_table.
    TYPES END OF ty_result.

    CLASS-METHODS prepare_for_run
      IMPORTING iv_run_uuid TYPE ztm_evt_run-run_uuid
      RETURNING VALUE(rs_result) TYPE ty_result
      RAISING zcx_tm_fo_local_evt.
  PRIVATE SECTION.
    TYPES BEGIN OF ty_plan.
    TYPES cid TYPE string.
    TYPES outbound_delivery TYPE ztm_evt_doc-outbound_delivery.
    TYPES processing_status TYPE ztm_evt_doc-processing_status.
    TYPES gi_status TYPE ztm_evt_doc-gi_status.
    TYPES picking_status TYPE ztm_evt_doc-picking_status.
    TYPES last_checked_at TYPE ztm_evt_doc-last_checked_at.
    TYPES END OF ty_plan.
    TYPES tt_plans TYPE SORTED TABLE OF ty_plan WITH UNIQUE KEY outbound_delivery.
    TYPES tt_uuids TYPE SORTED TABLE OF ztm_evt_doc-document_uuid WITH UNIQUE KEY table_line.
    TYPES ty_reported TYPE RESPONSE FOR REPORTED EARLY zi_tm_evt_run.
    CLASS-METHODS require_enabled RAISING zcx_tm_fo_local_evt.
    CLASS-METHODS error_text
      IMPORTING iv_context TYPE string is_reported TYPE ty_reported
      RETURNING VALUE(rv_text) TYPE string.
ENDCLASS.

CLASS zcl_tm_evt_doc_planner IMPLEMENTATION.
  METHOD require_enabled.
    IF zcl_tm_evt_user_access=>is_current_user_enabled( ) <> abap_true.
      RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
        iv_detail = 'Automatic TM processing is disabled; no document plan was requested.' ).
    ENDIF.
  ENDMETHOD.

  METHOD error_text.
    rv_text = iv_context.
    LOOP AT is_reported-run INTO DATA(run_message).
      IF run_message-%msg IS BOUND.
        rv_text = |{ rv_text } { run_message-%msg->if_message~get_text( ) }|.
      ENDIF.
    ENDLOOP.
    LOOP AT is_reported-document INTO DATA(document_message).
      IF document_message-%msg IS BOUND.
        rv_text = |{ rv_text } { document_message-%msg->if_message~get_text( ) }|.
      ENDIF.
    ENDLOOP.
  ENDMETHOD.

  METHOD prepare_for_run.
    require_enabled( ).
    IF iv_run_uuid IS INITIAL.
      RAISE EXCEPTION NEW zcx_tm_fo_local_evt( iv_detail = 'RunUUID is required for document planning.' ).
    ENDIF.
    rs_result-run_uuid = iv_run_uuid.
    TRY.
        SET LOCKS ENTITY zi_tm_evt_run
          FROM VALUE #( ( RunUUID = iv_run_uuid ) )
          FAILED DATA(lock_failed) REPORTED DATA(lock_reported).
        IF lock_failed IS NOT INITIAL.
          RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
            iv_detail = |Processing run { iv_run_uuid } could not be locked; retry after its lock is released.| ).
        ENDIF.
        SELECT SINGLE FROM ztm_evt_run
          FIELDS run_uuid, freight_order_uuid, origin_user, requested_at,
                 source_event_at, processing_status, current_step
          WHERE run_uuid = @iv_run_uuid
          INTO @DATA(run).
        IF sy-subrc <> 0 OR run-freight_order_uuid IS INITIAL
           OR run-requested_at IS INITIAL OR run-source_event_at IS INITIAL.
          RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
            iv_detail = 'A saved processing run with a completed source phase is required.' ).
        ENDIF.
        DATA(runtime_user) = cl_abap_context_info=>get_user_technical_name( ).
        IF run-origin_user IS INITIAL OR run-origin_user <> runtime_user.
          RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
            iv_detail = 'Only the verified originating user may prepare this document plan.' ).
        ENDIF.
        IF run-current_step <> 'GOODS_ISSUE' OR run-processing_status <> 'W'.
          RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
            iv_detail = 'The processing run is not waiting in the GOODS_ISSUE phase.' ).
        ENDIF.

        DATA(references) = zcl_tm_fo_dlv_resolver=>resolve( run-freight_order_uuid ).
        IF references-reference_coverage_complete <> abap_true.
          RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
            iv_detail = 'The freight order delivery references are incomplete; no document plan was created.' ).
        ENDIF.
        APPEND LINES OF references-messages TO rs_result-messages.
        DATA plans TYPE tt_plans.
        LOOP AT references-deliveries INTO DATA(delivery_id).
          DATA(classification) = zcl_tm_dlv_classifier=>classify_delivery( CONV string( delivery_id ) ).
          APPEND LINES OF classification-messages TO rs_result-messages.
          IF classification-route = zcl_tm_dlv_classifier=>co_route_no_gi.
            CONTINUE.
          ENDIF.
          IF classification-route <> zcl_tm_dlv_classifier=>co_route_im
             OR classification-verified_im_delivery <> abap_true.
            RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
              iv_detail = |Delivery { delivery_id }: this implementation step supports verified IM plans only. Warehouse planning must be completed before this run can proceed.| ).
          ENDIF.
          INSERT VALUE #( cid = cl_system_uuid=>create_uuid_c32_static( )
                          outbound_delivery = delivery_id
                          processing_status = COND #( WHEN classification-gi_completed = abap_true THEN 'S' ELSE 'N' )
                          gi_status = classification-gi_status
                          picking_status = classification-picking_status
                          last_checked_at = utclong_current( ) ) INTO TABLE plans.
        ENDLOOP.

        READ ENTITIES OF zi_tm_evt_run
          ENTITY Run BY \_Documents ALL FIELDS
          WITH VALUE #( ( RunUUID = iv_run_uuid ) )
          RESULT DATA(documents) FAILED DATA(read_failed) REPORTED DATA(read_reported).
        IF read_failed IS NOT INITIAL.
          RAISE EXCEPTION NEW zcx_tm_fo_local_evt( iv_detail = error_text(
            iv_context = 'Existing processing documents could not be read.' is_reported = read_reported ) ).
        ENDIF.
        DATA existing_count TYPE i.
        existing_count = lines( documents ).
        DATA mapped_ids TYPE tt_uuids.
        IF documents IS INITIAL AND plans IS NOT INITIAL.
          require_enabled( ).
          MODIFY ENTITIES OF zi_tm_evt_run
            ENTITY Run CREATE BY \_Documents
            FIELDS ( DocumentRole OutboundDelivery ProcessingStatus GIStatus
                     PickingStatus AttemptCount LastCheckedAt )
            WITH VALUE #( ( RunUUID = iv_run_uuid
              %target = VALUE #( FOR planned IN plans
                ( %cid = planned-cid DocumentRole = 'I'
                  OutboundDelivery = planned-outbound_delivery
                  ProcessingStatus = planned-processing_status
                  GIStatus = planned-gi_status PickingStatus = planned-picking_status
                  AttemptCount = 0 LastCheckedAt = planned-last_checked_at ) ) ) )
            MAPPED DATA(mapped) FAILED DATA(create_failed) REPORTED DATA(create_reported).
          IF create_failed IS NOT INITIAL OR lines( mapped-document ) <> lines( plans ).
            RAISE EXCEPTION NEW zcx_tm_fo_local_evt( iv_detail = error_text(
              iv_context = 'Processing document creation failed.' is_reported = create_reported ) ).
          ENDIF.
          LOOP AT mapped-document INTO DATA(mapped_document).
            IF mapped_document-DocumentUUID IS INITIAL.
              RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
                iv_detail = 'Document creation returned an empty DocumentUUID.' ).
            ENDIF.
            INSERT mapped_document-DocumentUUID INTO TABLE mapped_ids.
            IF sy-subrc <> 0.
              RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
                iv_detail = 'Document creation returned duplicate DocumentUUID values.' ).
            ENDIF.
          ENDLOOP.
          READ ENTITIES OF zi_tm_evt_run
            ENTITY Run BY \_Documents ALL FIELDS
            WITH VALUE #( ( RunUUID = iv_run_uuid ) )
            RESULT documents FAILED read_failed REPORTED read_reported.
          IF read_failed IS NOT INITIAL.
            RAISE EXCEPTION NEW zcx_tm_fo_local_evt( iv_detail = error_text(
              iv_context = 'The created document association could not be verified.' is_reported = read_reported ) ).
          ENDIF.
          rs_result-created_count = lines( plans ).
        ELSE.
          rs_result-reused_count = existing_count.
        ENDIF.

        IF lines( documents ) <> lines( plans ).
          RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
            iv_detail = 'The existing document set differs from the current IM plan; no replacement plan is allowed.' ).
        ENDIF.
        DATA verified_deliveries TYPE zcl_tm_fo_dlv_resolver=>tt_delivery_ids.
        LOOP AT documents INTO DATA(document).
          IF document-RunUUID <> iv_run_uuid OR document-DocumentUUID IS INITIAL
             OR document-DocumentRole <> 'I' OR document-WarehouseDocUUID IS NOT INITIAL
             OR document-WarehouseOrder IS NOT INITIAL OR document-Warehouse IS NOT INITIAL.
            RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
              iv_detail = 'The document identity, role or parent association differs from the IM plan.' ).
          ENDIF.
          READ TABLE plans INTO DATA(plan)
            WITH TABLE KEY outbound_delivery = document-OutboundDelivery.
          IF sy-subrc <> 0.
            RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
              iv_detail = 'An existing processing document is not assigned to the current freight order plan.' ).
          ENDIF.
          INSERT document-OutboundDelivery INTO TABLE verified_deliveries.
          IF sy-subrc <> 0.
            RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
              iv_detail = 'The processing run contains duplicate ERP delivery documents.' ).
          ENDIF.
          IF rs_result-created_count > 0
             AND NOT line_exists( mapped_ids[ table_line = document-DocumentUUID ] ).
            RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
              iv_detail = 'A created processing document does not match the returned UUID mapping.' ).
          ENDIF.
          IF document-ProcessingStatus = 'S' AND plan-gi_status <> 'C'.
            RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
              iv_detail = 'A previously successful document has incomplete current GI; a new Ready run or outcome review is required.' ).
          ENDIF.
          APPEND VALUE #( document_uuid = document-DocumentUUID
                          outbound_delivery = document-OutboundDelivery
                          document_role = document-DocumentRole
                          processing_status = document-ProcessingStatus
                          gi_status = document-GIStatus picking_status = document-PickingStatus )
            TO rs_result-documents.
        ENDLOOP.
        require_enabled( ).
        APPEND |IM document plan prepared in the RAP buffer: created={ rs_result-created_count }, reused={ rs_result-reused_count }. No goods issue request was sent.|
          TO rs_result-messages.
        "The caller owns save and rollback. Existing attempt state is never reset.
      CATCH zcx_tm_fo_local_evt INTO DATA(planning_error).
        RAISE EXCEPTION planning_error.
      CATCH cx_root INTO DATA(error).
        RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
          iv_detail = |Document planning failed: { error->get_text( ) }| previous = error ).
    ENDTRY.
  ENDMETHOD.

  METHOD if_oo_adt_classrun~main.
    CONSTANTS fo_uuid TYPE ztm_evt_run-freight_order_uuid
      VALUE '42010AEF822F1FD1BA986236031848F3'.
    DATA selected_run_uuid TYPE ztm_evt_run-run_uuid.
    DATA simulation_ok TYPE abap_bool.
    DATA same_documents TYPE abap_bool.
    DATA probe_ok TYPE abap_bool.
    ROLLBACK ENTITIES.
    TRY.
        DATA(runtime_user) = cl_abap_context_info=>get_user_technical_name( ).
        out->write( |Runtime user: { runtime_user }; client: { sy-mandt }.| ).
        out->write( 'This probe simulates early save and rolls back the document plan.' ).
        SELECT FROM ztm_evt_run FIELDS run_uuid, requested_at
          WHERE freight_order_uuid = @fo_uuid AND origin_user = @runtime_user
            AND current_step = 'GOODS_ISSUE' AND processing_status = 'W'
          INTO TABLE @DATA(candidates).
        SORT candidates BY requested_at DESCENDING.
        IF candidates IS INITIAL.
          out->write( 'No saved GOODS_ISSUE run owned by this user was found for the test freight order.' ).
          RETURN.
        ENDIF.
        selected_run_uuid = candidates[ 1 ]-run_uuid.
        out->write( |Selected RunUUID: { selected_run_uuid }.| ).
        SELECT SINGLE * FROM ztm_evt_run
          WHERE run_uuid = @selected_run_uuid INTO @DATA(before_run).
        SELECT * FROM ztm_evt_doc WHERE run_uuid = @selected_run_uuid
          INTO TABLE @DATA(before_documents).
        SORT before_documents BY document_uuid.

        DATA(first_plan) = prepare_for_run( selected_run_uuid ).
        DATA(second_plan) = prepare_for_run( selected_run_uuid ).
        out->write( data = first_plan name = 'FIRST_PREPARE' ).
        out->write( data = second_plan name = 'SECOND_PREPARE' ).
        SORT first_plan-documents BY document_uuid.
        SORT second_plan-documents BY document_uuid.
        same_documents = xsdbool( first_plan-documents = second_plan-documents
          AND second_plan-created_count = 0 ).
        out->write( |SAME_DOCUMENT_IDENTITIES: { same_documents }.| ).

        COMMIT ENTITIES IN SIMULATION MODE
          RESPONSE OF zi_tm_evt_run FAILED DATA(save_failed) REPORTED DATA(save_reported).
        DATA(save_subrc) = sy-subrc.
        simulation_ok = xsdbool( save_subrc = 0 AND save_failed IS INITIAL ).
        out->write( |EARLY_SAVE_SUBRC: { save_subrc }; SIMULATION_ACCEPTED: { simulation_ok }.| ).
        IF simulation_ok <> abap_true.
          out->write( 'Early save rejected the document plan.' ).
          LOOP AT save_reported-run INTO DATA(save_run_message).
            IF save_run_message-%msg IS BOUND.
              out->write( save_run_message-%msg->if_message~get_text( ) ).
            ENDIF.
          ENDLOOP.
          LOOP AT save_reported-document INTO DATA(save_document_message).
            IF save_document_message-%msg IS BOUND.
              out->write( save_document_message-%msg->if_message~get_text( ) ).
            ENDIF.
          ENDLOOP.
        ENDIF.
        probe_ok = xsdbool( same_documents = abap_true AND simulation_ok = abap_true ).
      CATCH cx_root INTO DATA(error).
        out->write( |Document plan probe failed: { error->get_text( ) }| ).
    ENDTRY.
    ROLLBACK ENTITIES.
    IF selected_run_uuid IS NOT INITIAL.
      SELECT SINGLE * FROM ztm_evt_run
        WHERE run_uuid = @selected_run_uuid INTO @DATA(after_run).
      SELECT * FROM ztm_evt_doc WHERE run_uuid = @selected_run_uuid
        INTO TABLE @DATA(after_documents).
      SORT after_documents BY document_uuid.
      DATA(database_unchanged) = xsdbool( before_run = after_run AND before_documents = after_documents ).
      out->write( |DATABASE_UNCHANGED: { database_unchanged }.| ).
      IF database_unchanged <> abap_true.
        probe_ok = abap_false.
      ENDIF.
    ENDIF.
    IF probe_ok = abap_true.
      out->write( 'PASS: IM_DOCUMENT_PLAN. UUID mapping, parent identity, reuse and early save were verified.' ).
    ELSE.
      out->write( 'FAIL: IM_DOCUMENT_PLAN. Inspect the messages above.' ).
    ENDIF.
    out->write( 'No goods issue, event or event log was created by this probe.' ).
  ENDMETHOD.
ENDCLASS.

