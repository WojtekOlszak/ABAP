CLASS zcl_tm_evt_run_starter DEFINITION PUBLIC FINAL CREATE PRIVATE.
  PUBLIC SECTION.
    CONSTANTS co_status_new TYPE ztm_evt_run-processing_status VALUE 'N'.
    CONSTANTS co_step_source_events TYPE ztm_evt_run-current_step
      VALUE 'SOURCE_EVENTS'.

    CLASS-METHODS create_for_current_user
      IMPORTING iv_freight_order_uuid TYPE ztm_evt_run-freight_order_uuid
      RETURNING VALUE(rv_run_uuid) TYPE ztm_evt_run-run_uuid
      RAISING zcx_tm_fo_local_evt.
ENDCLASS.

CLASS zcl_tm_evt_run_starter IMPLEMENTATION.
  METHOD create_for_current_user.
    "The caller must verify the Ready trigger before using this helper.
    "The originating user and request time are never caller parameters.
    "The surrounding RAP transaction owns save, commit, and rollback.
    TRY.
        DATA(runtime_user) = cl_abap_context_info=>get_user_technical_name( ).
        IF runtime_user IS INITIAL OR strlen( runtime_user ) > 12.
          RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
            iv_detail = 'The runtime user is missing or exceeds the supported technical user name length; no processing run was requested.' ).
        ENDIF.

        IF zcl_tm_evt_user_access=>is_current_user_enabled( ) <> abap_true.
          RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
            iv_detail = |Automatic TM processing is disabled for runtime user { runtime_user }; no processing run was requested.| ).
        ENDIF.
        IF iv_freight_order_uuid IS INITIAL.
          RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
            iv_detail = 'FreightOrderUUID is required; no processing run was requested.' ).
        ENDIF.

        "Each EML request gets its own content ID, including when the
        "caller requests multiple runs in one transaction.
        DATA(create_cid) = cl_system_uuid=>create_uuid_c32_static( ).
        DATA(requested_at) = utclong_current( ).

        MODIFY ENTITIES OF zi_tm_evt_run
          ENTITY Run
          CREATE FIELDS ( FreightOrderUUID OriginUser RequestedAt
                          ProcessingStatus CurrentStep RetryCount )
          WITH VALUE #(
            ( %cid = create_cid
              FreightOrderUUID = iv_freight_order_uuid
              OriginUser = runtime_user
              RequestedAt = requested_at
              ProcessingStatus = co_status_new
              CurrentStep = co_step_source_events
              RetryCount = 0 ) )
          MAPPED DATA(mapped)
          FAILED DATA(failed)
          REPORTED DATA(reported).

        IF failed IS NOT INITIAL OR lines( mapped-run ) <> 1.
          DATA(detail) = |Processing run creation failed for freight order { iv_freight_order_uuid }.|.
          LOOP AT reported-run INTO DATA(run_message).
            IF run_message-%msg IS BOUND.
              detail = |{ detail } { run_message-%msg->if_message~get_text( ) }|.
            ENDIF.
          ENDLOOP.
          RAISE EXCEPTION NEW zcx_tm_fo_local_evt( iv_detail = detail ).
        ENDIF.

        DATA(mapped_run) = mapped-run[ 1 ].
        IF mapped_run-%cid <> create_cid OR mapped_run-RunUUID IS INITIAL.
          RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
            iv_detail = 'Processing run creation did not return the expected request mapping and RunUUID.' ).
        ENDIF.
        rv_run_uuid = mapped_run-RunUUID.

      CATCH zcx_tm_fo_local_evt INTO DATA(run_error).
        RAISE EXCEPTION run_error.
      CATCH cx_root INTO DATA(error).
        RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
          iv_detail = |Processing run request failed: { error->get_text( ) }|
          previous = error ).
    ENDTRY.
  ENDMETHOD.
ENDCLASS.

