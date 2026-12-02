"Paste this source into Local Types / CCIMP of ZCL_TM_FO_EXEC_EVENTS.
CLASS lhe_execution_changed DEFINITION
  INHERITING FROM cl_abap_behavior_event_handler.
  PRIVATE SECTION.
    METHODS on_execution_changed FOR ENTITY EVENT
      changed_instances FOR FreightOrder~ExecStatusChanged.
    METHODS assert_current_user_enabled
      RAISING zcx_tm_fo_local_evt.
ENDCLASS.

CLASS lhe_execution_changed IMPLEMENTATION.
  METHOD on_execution_changed.
    CHECK changed_instances IS NOT INITIAL.
    DATA(ready_instances) = changed_instances.
    DELETE ready_instances
      WHERE TransportationOrderExecSts <> '07'
         OR __before-TransportationOrderExecSts = '07'.
    CHECK ready_instances IS NOT INITIAL.
    SORT ready_instances BY TransportationOrderUUID.
    DELETE ADJACENT DUPLICATES FROM ready_instances
      COMPARING TransportationOrderUUID.

    TYPES BEGIN OF ty_request_context.
    TYPES run_uuid TYPE ztm_evt_run-run_uuid.
    TYPES run_time TYPE utclong.
    TYPES order_id TYPE string.
    TYPES order_uuid TYPE string.
    TYPES END OF ty_request_context.
    DATA contexts TYPE STANDARD TABLE OF ty_request_context WITH EMPTY KEY.
    DATA active_order_id TYPE string.
    DATA active_order_uuid TYPE string.
    DATA active_run_uuid TYPE ztm_evt_run-run_uuid.
    DATA active_run_time TYPE utclong.

    TRY.
        "No run is created for a switch-OFF Ready notification.
        CHECK zcl_tm_evt_user_access=>is_current_user_enabled( ) = abap_true.
        LOOP AT ready_instances INTO DATA(ready_instance).
          active_order_id = |{ ready_instance-TransportationOrder ALPHA = OUT }|.
          active_order_uuid = |{ ready_instance-TransportationOrderUUID }|.
          CLEAR active_run_uuid.
          active_run_time = utclong_current( ).
          active_run_uuid = zcl_tm_evt_run_starter=>create_for_current_user(
            iv_freight_order_uuid = ready_instance-TransportationOrderUUID ).
          READ ENTITIES OF zi_tm_evt_run
            ENTITY Run
            FIELDS ( RequestedAt )
            WITH VALUE #( ( RunUUID = active_run_uuid ) )
            RESULT DATA(runs)
            FAILED DATA(read_failed)
            REPORTED DATA(read_reported).
          IF read_failed IS NOT INITIAL OR lines( runs ) <> 1.
            RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
              iv_detail = 'The buffered processing request could not be read; no request was committed.' ).
          ENDIF.
          active_run_time = runs[ 1 ]-RequestedAt.
          APPEND VALUE #(
            run_uuid = active_run_uuid run_time = active_run_time
            order_id = active_order_id order_uuid = active_order_uuid ) TO contexts.
        ENDLOOP.

        IF contexts IS NOT INITIAL.
          assert_current_user_enabled( ).
          "The framework commits the run and ProcessingRequested together.
          "Source actions execute later in the saved-run consumer.
          cl_abap_tx=>save( ).
          LOOP AT contexts INTO DATA(context).
            zcl_tm_fo_evt_log=>write_success(
              iv_order_id = context-order_id
              iv_order_uuid = context-order_uuid
              iv_run_time = context-run_time
              iv_text = |Run UUID: { context-run_uuid }. Automatic processing requested; source event execution is pending.|
              iv_changed = abap_false ).
          ENDLOOP.
        ENDIF.
      CATCH cx_root INTO DATA(error).
        DATA consumer_error TYPE REF TO zcx_tm_fo_local_evt.
        IF error IS INSTANCE OF zcx_tm_fo_local_evt.
          consumer_error = CAST #( error ).
        ELSE.
          consumer_error = NEW zcx_tm_fo_local_evt(
            iv_detail = error->get_text( ) previous = error ).
        ENDIF.
        IF active_order_uuid IS NOT INITIAL
           AND NOT line_exists( contexts[ order_uuid = active_order_uuid ] ).
          APPEND VALUE #(
            run_uuid = active_run_uuid run_time = active_run_time
            order_id = active_order_id order_uuid = active_order_uuid ) TO contexts.
        ENDIF.
        DATA log_errors TYPE string.
        LOOP AT contexts INTO DATA(failure_context).
          TRY.
              zcl_tm_fo_evt_log=>write_failure(
                iv_order_id = failure_context-order_id
                iv_order_uuid = failure_context-order_uuid
                iv_run_time = failure_context-run_time
                iv_text = |Run UUID: { failure_context-run_uuid }. Processing request failed: { consumer_error->get_text( ) } Newly created requests from this attempt will be rolled back; the original Ready save is retained.| ).
            CATCH cx_root INTO DATA(log_error).
              log_errors = |{ log_errors } { log_error->get_text( ) }|.
          ENDTRY.
        ENDLOOP.
        IF log_errors IS NOT INITIAL.
          RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
            iv_detail = |{ consumer_error->get_text( ) } Application log write failed: { log_errors }|
            previous = consumer_error ).
        ENDIF.
        RAISE EXCEPTION consumer_error.
    ENDTRY.
  ENDMETHOD.

  METHOD assert_current_user_enabled.
    IF zcl_tm_evt_user_access=>is_current_user_enabled( ) <> abap_true.
      RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
        iv_detail = 'Automatic TM processing is disabled; no processing request may be saved.' ).
    ENDIF.
  ENDMETHOD.
ENDCLASS.

