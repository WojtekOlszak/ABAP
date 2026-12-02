"Paste this source into Local Types / CCIMP of ZCL_TM_EVT_RUN_EVENTS.
CLASS lhe_run_requested DEFINITION
  INHERITING FROM cl_abap_behavior_event_handler.
  PRIVATE SECTION.
    METHODS on_processing_requested FOR ENTITY EVENT
      requested_runs FOR Run~ProcessingRequested.

    METHODS assert_current_user_enabled
      RAISING zcx_tm_fo_local_evt.

    METHODS actual_to_utclong
      IMPORTING iv_actual TYPE any
      RETURNING VALUE(rv_actual) TYPE utclong
      RAISING zcx_tm_fo_local_evt.

    METHODS fill_parameters
      IMPORTING iv_stop_uuid TYPE any
                iv_event_code TYPE string
                iv_timestamp TYPE timestamp
                iv_utclong TYPE utclong
      CHANGING cs_parameter TYPE any
      RAISING zcx_tm_fo_local_evt.
ENDCLASS.

CLASS lhe_run_requested IMPLEMENTATION.
  METHOD on_processing_requested.
    CHECK requested_runs IS NOT INITIAL.
    DATA(run_requests) = requested_runs.
    SORT run_requests BY RunUUID.
    DELETE ADJACENT DUPLICATES FROM run_requests COMPARING RunUUID.

    TYPES BEGIN OF ty_log_context.
    TYPES run_uuid TYPE ztm_evt_run-run_uuid.
    TYPES run_time TYPE utclong.
    TYPES source_event_at TYPE utclong.
    TYPES advance_run TYPE abap_bool.
    TYPES order_id TYPE string.
    TYPES order_uuid TYPE string.
    TYPES success_text TYPE string.
    TYPES recall_info TYPE string.
    TYPES changed TYPE abap_bool.
    TYPES END OF ty_log_context.
    TYPES BEGIN OF ty_recall_state.
    TYPES TransportationOrderEventUUID
      TYPE i_transportationorderevent-TransportationOrderEventUUID.
    TYPES TranspOrdEventIsRecalled
      TYPE i_transportationorderevent-TranspOrdEventIsRecalled.
    TYPES TranspOrdEvtActualDateTime
      TYPE i_transportationorderevent-TranspOrdEvtActualDateTime.
    TYPES END OF ty_recall_state.
    DATA recall_states TYPE HASHED TABLE OF ty_recall_state
      WITH UNIQUE KEY TransportationOrderEventUUID.
    DATA log_contexts TYPE STANDARD TABLE OF ty_log_context WITH EMPTY KEY.
    DATA active_run_uuid TYPE ztm_evt_run-run_uuid.
    DATA active_run_time TYPE utclong.
    DATA active_order_uuid TYPE string.
    DATA active_order_id TYPE string.
    DATA active_stage TYPE string VALUE 'Processing run lock'.
    DATA event_timestamp TYPE timestamp.
    DATA event_utclong TYPE utclong.

    TRY.
        DATA(runtime_user) = cl_abap_context_info=>get_user_technical_name( ).
        LOOP AT run_requests INTO DATA(requested_run).
          CLEAR: active_order_uuid, active_order_id.
          active_run_uuid = requested_run-RunUUID.
          GET TIME STAMP FIELD event_timestamp.
          event_utclong = utclong_current( ).
          active_run_time = event_utclong.
          IF active_run_uuid IS INITIAL.
            RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
              iv_detail = 'ProcessingRequested has no RunUUID; no source action was executed.' ).
          ENDIF.

          active_stage = 'Processing run lock'.
          SET LOCKS ENTITY zi_tm_evt_run
            FROM VALUE #( ( RunUUID = active_run_uuid ) )
            FAILED DATA(lock_failed)
            REPORTED DATA(lock_reported).
          IF lock_failed IS NOT INITIAL.
            RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
              iv_detail = |Processing run { active_run_uuid } could not be locked; retry the same saved request after the lock is released.| ).
          ENDIF.

          "Read committed registry data under the run lock. Writes below
          "use normal EML authorization; the registry has no read DCL.
          active_stage = 'Saved processing run read'.
          SELECT SINGLE FROM ztm_evt_run
            FIELDS run_uuid AS RunUUID,
                   freight_order_uuid AS FreightOrderUUID,
                   origin_user AS OriginUser,
                   requested_at AS RequestedAt,
                   processing_status AS ProcessingStatus,
                   current_step AS CurrentStep
            WHERE run_uuid = @active_run_uuid
            INTO @DATA(run).
          IF sy-subrc <> 0 OR run-FreightOrderUUID IS INITIAL
             OR run-RequestedAt IS INITIAL.
            RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
              iv_detail = |Saved processing run { active_run_uuid } is missing or incomplete; no source action was executed.| ).
          ENDIF.
          active_order_uuid = |{ run-FreightOrderUUID }|.
          active_run_time = run-RequestedAt.
          APPEND VALUE #(
            run_uuid = active_run_uuid
            run_time = active_run_time
            order_uuid = active_order_uuid )
            TO log_contexts ASSIGNING FIELD-SYMBOL(<log_context>).

          active_stage = 'Origin user check'.
          IF run-OriginUser IS INITIAL OR run-OriginUser <> runtime_user.
            RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
              iv_detail = |Origin-user mismatch for run { active_run_uuid }: saved origin={ run-OriginUser }, runtime user={ runtime_user }. No source action was executed.| ).
          ENDIF.
          assert_current_user_enabled( ).

          IF run-CurrentStep <> 'SOURCE_EVENTS' OR run-ProcessingStatus <> 'N'.
            <log_context>-success_text =
              |Source phase is no longer pending for this run (step={ run-CurrentStep }, status={ run-ProcessingStatus }); no source action was executed.|.
            CONTINUE.
          ENDIF.

          active_stage = 'Freight order read'.
          READ ENTITIES OF i_freightordertp
            ENTITY FreightOrder
            FIELDS ( TransportationOrder )
            WITH VALUE #( ( TransportationOrderUUID = run-FreightOrderUUID ) )
            RESULT DATA(freight_orders)
            FAILED DATA(header_failed)
            REPORTED DATA(header_reported).
          IF header_failed IS NOT INITIAL OR lines( freight_orders ) <> 1.
            RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
              iv_detail = |Freight order read failed for saved run { active_run_uuid }; inspect header_failed/header_reported.| ).
          ENDIF.
          DATA(freight_order) = freight_orders[ 1 ].
          active_order_id = |{ freight_order-TransportationOrder ALPHA = OUT }|.
          <log_context>-order_id = active_order_id.
          active_stage = `Route stop read`.

          READ ENTITIES OF i_freightordertp
            ENTITY FreightOrder BY \_FreightOrderStop
            FIELDS ( TransportationOrderStopUUID TranspOrdStopCategory
                     TranspOrdStopSequencePosition )
            WITH VALUE #( ( %tky = freight_order-%tky ) )
            RESULT DATA(stops)
            FAILED DATA(stop_failed)
            REPORTED DATA(stop_reported).
          IF stop_failed IS NOT INITIAL.
            RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
              iv_detail = 'Stop read failed; inspect stop_failed/stop_reported' ).
          ENDIF.
          "Intermediate locations can have both inbound and outbound
          "stops. Select the first route stop, rather than counting all O
          "stops as shipping points. This flow acts at the first source.
          SORT stops BY TranspOrdStopSequencePosition.
          IF stops IS INITIAL.
            RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
              iv_detail = 'No route stops were returned for the freight order.' ).
          ENDIF.
          IF stops[ 1 ]-TranspOrdStopSequencePosition IS INITIAL
             OR stops[ 1 ]-TranspOrdStopCategory <> 'O'.
            RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
              iv_detail = 'The first route stop must have a sequence position and be an outbound source stop.' ).
          ENDIF.
          IF lines( stops ) > 1.
            IF stops[ 1 ]-TranspOrdStopSequencePosition
                 = stops[ 2 ]-TranspOrdStopSequencePosition.
              RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
                iv_detail = 'The source route position is ambiguous; stop sequence positions must be unique.' ).
            ENDIF.
          ENDIF.
          DATA(stop) = stops[ 1 ].

          active_stage = `Existing event read`.
          READ ENTITIES OF i_freightordertp
            ENTITY FreightOrder BY \_FreightOrderEvent
            FIELDS ( TransportationOrderEventUUID
                     TransportationOrderStopUUID TranspOrdEventCode
                     TranspOrdEvtActualDateTime )
            WITH VALUE #( ( %tky = freight_order-%tky ) )
            RESULT DATA(events)
            FAILED DATA(event_failed)
            REPORTED DATA(event_reported).
          IF event_failed IS NOT INITIAL.
            RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
              iv_detail = 'Event read failed; inspect event_failed/event_reported' ).
          ENDIF.

          "The transactional event interface includes historical recalled
          "events but does not expose their recall flag. Resolve existing
          "UUIDs with the C1-released CDS view, using normal authorizations.
          active_stage = `Event recall state read`.
          CLEAR recall_states.
          IF events IS NOT INITIAL.
            SELECT TransportationOrderEventUUID, TranspOrdEventIsRecalled,
                   TranspOrdEvtActualDateTime
              FROM i_transportationorderevent
              FOR ALL ENTRIES IN @events
              WHERE TransportationOrderEventUUID = @events-TransportationOrderEventUUID
              INTO TABLE @recall_states.
          ENDIF.

          DATA checkout_exists TYPE abap_bool.
          DATA departure_exists TYPE abap_bool.
          DATA departure_was_active TYPE abap_bool.
          DATA matched_departure_details TYPE string.
          DATA recalled_checkouts TYPE i.
          DATA recalled_departures TYPE i.
          CLEAR: checkout_exists, departure_exists, matched_departure_details.
          CLEAR: recalled_checkouts, recalled_departures.
          LOOP AT events INTO DATA(event).
            CHECK event-TransportationOrderStopUUID
                    = stop-TransportationOrderStopUUID.
            CHECK event-TranspOrdEvtActualDateTime IS NOT INITIAL.
            CHECK event-TranspOrdEventCode = 'EP_CHECK_OUT'
               OR event-TranspOrdEventCode = 'EP_DEPARTURE'.
            READ TABLE recall_states INTO DATA(recall_state)
              WITH TABLE KEY TransportationOrderEventUUID = event-TransportationOrderEventUUID.
            IF sy-subrc <> 0.
              RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
                iv_detail = |Recall state is unavailable for event { event-TransportationOrderEventUUID }; check I_TransportationOrderEvent access and TM_PURORG read authorization| ).
            ENDIF.
            IF recall_state-TranspOrdEventIsRecalled = abap_true.
              IF event-TranspOrdEventCode = 'EP_CHECK_OUT'.
                recalled_checkouts = recalled_checkouts + 1.
              ELSE.
                recalled_departures = recalled_departures + 1.
              ENDIF.
              CONTINUE.
            ELSEIF recall_state-TranspOrdEventIsRecalled <> abap_false.
              RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
                iv_detail = |Unsupported recall flag { recall_state-TranspOrdEventIsRecalled } for event { event-TransportationOrderEventUUID }| ).
            ENDIF.
            CASE event-TranspOrdEventCode.
              WHEN 'EP_CHECK_OUT'.
                checkout_exists = abap_true.
              WHEN 'EP_DEPARTURE'.
                departure_exists = abap_true.
                <log_context>-source_event_at = actual_to_utclong(
                  event-TranspOrdEvtActualDateTime ).
                matched_departure_details =
                  |FreightOrderEvent read returned code={ event-TranspOrdEventCode }, stop UUID={ event-TransportationOrderStopUUID }, actual timestamp={ event-TranspOrdEvtActualDateTime }.|.
            ENDCASE.
          ENDLOOP.
          IF recalled_checkouts > 0 OR recalled_departures > 0.
            <log_context>-recall_info =
              |Ignored recalled historical events: CHECKOUT={ recalled_checkouts }, DEPARTURE={ recalled_departures }.|.
          ENDIF.
          IF checkout_exists = abap_true AND departure_exists = abap_true.
            <log_context>-advance_run = abap_true.
            <log_context>-success_text =
              |Source CHECKOUT and DEPARTURE are already active; no source action was required. { matched_departure_details }|.
            CONTINUE.
          ENDIF.
          departure_was_active = departure_exists.

          DATA actions TYPE TABLE FOR ACTION IMPORT
            i_freightordertp~ReportEvent.
          CLEAR actions.
          APPEND INITIAL LINE TO actions ASSIGNING FIELD-SYMBOL(<action>).
          <action>-%tky = freight_order-%tky.

          IF checkout_exists = abap_false.
            IF departure_exists = abap_true.
              event_utclong = <log_context>-source_event_at.
              event_timestamp = cl_abap_tstmp=>utclong2tstmp_short( event_utclong ).
              <log_context>-recall_info = |{ <log_context>-recall_info } Missing CHECKOUT is being restored using the active DEPARTURE time { event_utclong } UTC.|.
            ENDIF.
            active_stage = `CHECKOUT`.
            fill_parameters(
              EXPORTING iv_stop_uuid = stop-TransportationOrderStopUUID
                        iv_event_code = 'EP_CHECK_OUT'
                        iv_timestamp = event_timestamp
                        iv_utclong = event_utclong
              CHANGING cs_parameter = <action>-%param ).

            "ReportEvent's abstract parameter uses WITH CONTROL. Values
            "alone do not supply a field; mark every populated field.
            <action>-%param-%control-TranspOrdEventCode = if_abap_behv=>mk-on.
            <action>-%param-%control-TransportationOrderStopUUID = if_abap_behv=>mk-on.
            <action>-%param-%control-TranspOrdEvtActualDateTime = if_abap_behv=>mk-on.

            assert_current_user_enabled( ).
            MODIFY ENTITIES OF i_freightordertp
              ENTITY FreightOrder EXECUTE ReportEvent FROM actions
              FAILED DATA(checkout_failed)
              REPORTED DATA(checkout_reported).
            IF checkout_failed IS NOT INITIAL.
              DATA(checkout_detail) =
                `CHECKOUT failed; DEPARTURE was not called.`.
              LOOP AT checkout_reported-FreightOrder
                INTO DATA(checkout_message).
                IF checkout_message-%msg IS BOUND.
                  checkout_detail = |{ checkout_detail } |
                    && checkout_message-%msg->if_message~get_text( ).
                ENDIF.
              ENDLOOP.
              RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
                iv_detail = checkout_detail ).
            ENDIF.
            <log_context>-changed = abap_true.
          ENDIF.

          "The saved processing request authorizes this source phase.
          "Both actions are executed in this consumer's RAP transaction.
          "Read the buffer again: checkout might have implied departure.
          active_stage = `Event recheck after CHECKOUT`.
          CLEAR: matched_departure_details, departure_exists.
          READ ENTITIES OF i_freightordertp
            ENTITY FreightOrder BY \_FreightOrderEvent
            FIELDS ( TransportationOrderEventUUID
                     TransportationOrderStopUUID TranspOrdEventCode
                     TranspOrdEvtActualDateTime )
            WITH VALUE #( ( %tky = freight_order-%tky ) )
            RESULT DATA(events_after_checkout)
            FAILED DATA(recheck_failed)
            REPORTED DATA(recheck_reported).
          IF recheck_failed IS NOT INITIAL.
            RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
              iv_detail = 'Event recheck failed; inspect recheck_failed/recheck_reported' ).
          ENDIF.
          LOOP AT events_after_checkout INTO DATA(event_after_checkout).
            IF event_after_checkout-TransportationOrderStopUUID
                 = stop-TransportationOrderStopUUID
               AND event_after_checkout-TranspOrdEventCode = 'EP_DEPARTURE'
               AND event_after_checkout-TranspOrdEvtActualDateTime IS NOT INITIAL.
              "Retain the pre-action recall state for persisted UUIDs. A
              "new UUID returned from the RAP buffer was created during
              "this transaction and has no committed CDS row yet.
              READ TABLE recall_states INTO DATA(recheck_recall_state)
                WITH TABLE KEY TransportationOrderEventUUID = event_after_checkout-TransportationOrderEventUUID.
              IF sy-subrc = 0.
                IF recheck_recall_state-TranspOrdEventIsRecalled = abap_true.
                  "Do not guess if SAP reused a historical recalled UUID
                  "and changed its timestamp in the transaction buffer.
                  IF event_after_checkout-TranspOrdEvtActualDateTime
                       <> recheck_recall_state-TranspOrdEvtActualDateTime.
                    RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
                      iv_detail = |Historical recalled DEPARTURE { event_after_checkout-TransportationOrderEventUUID } changed during CHECKOUT; its current recall state cannot be verified from the transactional interface| ).
                  ENDIF.
                  CONTINUE.
                ELSEIF recheck_recall_state-TranspOrdEventIsRecalled <> abap_false.
                  RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
                    iv_detail = |Unsupported recall flag { recheck_recall_state-TranspOrdEventIsRecalled } for event { event_after_checkout-TransportationOrderEventUUID }| ).
                ENDIF.
              ELSEIF line_exists(
                events[ KEY id COMPONENTS
                        TransportationOrderEventUUID = event_after_checkout-TransportationOrderEventUUID ] ).
                "An existing UUID with no visible recall row may be
                "authorization-filtered. It must not count as active.
                RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
                  iv_detail = |Recall state is unavailable for existing DEPARTURE { event_after_checkout-TransportationOrderEventUUID }; check I_TransportationOrderEvent access| ).
              ENDIF.
              departure_exists = abap_true.
              <log_context>-source_event_at = actual_to_utclong(
                event_after_checkout-TranspOrdEvtActualDateTime ).
              matched_departure_details =
                |FreightOrderEvent recheck returned code={ event_after_checkout-TranspOrdEventCode }, stop UUID={ event_after_checkout-TransportationOrderStopUUID }, actual timestamp={ event_after_checkout-TranspOrdEvtActualDateTime }.|.
              EXIT.
            ENDIF.
          ENDLOOP.
          IF departure_exists = abap_true.
            <log_context>-success_text = COND string(
              WHEN departure_was_active = abap_true
              THEN 'DEPARTURE was already active; missing CHECKOUT was restored successfully.'
              WHEN checkout_exists = abap_true
              THEN `Source CHECKOUT and DEPARTURE are already active; no source action was required.`
              ELSE `CHECKOUT and DEPARTURE were reported successfully; DEPARTURE was generated as a subsequent event.` ).
            <log_context>-success_text =
              |{ <log_context>-success_text } { matched_departure_details }|.
            <log_context>-advance_run = abap_true.
            CONTINUE.
          ENDIF.

          active_stage = `DEPARTURE`.
          fill_parameters(
            EXPORTING iv_stop_uuid = stop-TransportationOrderStopUUID
                      iv_event_code = 'EP_DEPARTURE'
                      iv_timestamp = event_timestamp
                      iv_utclong = event_utclong
            CHANGING cs_parameter = <action>-%param ).

          "Supply the populated fields for departure as well.
          <action>-%param-%control-TranspOrdEventCode = if_abap_behv=>mk-on.
          <action>-%param-%control-TransportationOrderStopUUID = if_abap_behv=>mk-on.
          <action>-%param-%control-TranspOrdEvtActualDateTime = if_abap_behv=>mk-on.

          assert_current_user_enabled( ).
          MODIFY ENTITIES OF i_freightordertp
            ENTITY FreightOrder EXECUTE ReportEvent FROM actions
            FAILED DATA(departure_failed)
            REPORTED DATA(departure_reported).
          IF departure_failed IS NOT INITIAL.
            DATA(departure_detail) =
              `DEPARTURE failed; event changes from this run will be rolled back.`.
            LOOP AT departure_reported-FreightOrder
              INTO DATA(departure_message).
              IF departure_message-%msg IS BOUND.
                departure_detail = |{ departure_detail } |
                  && departure_message-%msg->if_message~get_text( ).
              ENDIF.
            ENDLOOP.
            RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
              iv_detail = departure_detail ).
          ENDIF.
          <log_context>-changed = abap_true.
          <log_context>-advance_run = abap_true.
          <log_context>-source_event_at = actual_to_utclong(
            <action>-%param-TranspOrdEvtActualDateTime ).
          <log_context>-success_text = COND string(
            WHEN checkout_exists = abap_true
            THEN `CHECKOUT was already reported; DEPARTURE was reported successfully.`
            ELSE `CHECKOUT and DEPARTURE were reported successfully.` ).
        ENDLOOP.

        IF log_contexts IS NOT INITIAL.
          LOOP AT log_contexts INTO DATA(completed_context)
            WHERE advance_run = abap_true.
            active_run_uuid = completed_context-run_uuid.
            active_run_time = completed_context-run_time.
            active_order_uuid = completed_context-order_uuid.
            active_order_id = completed_context-order_id.
            active_stage = 'Source phase progress update'.
            assert_current_user_enabled( ).
            MODIFY ENTITIES OF zi_tm_evt_run
              ENTITY Run
              UPDATE FIELDS ( SourceEventAt CurrentStep ProcessingStatus )
              WITH VALUE #( ( RunUUID = completed_context-run_uuid
                              SourceEventAt = completed_context-source_event_at
                              CurrentStep = 'GOODS_ISSUE'
                              ProcessingStatus = 'W' ) )
              FAILED DATA(progress_failed)
              REPORTED DATA(progress_reported).
            IF progress_failed IS NOT INITIAL.
              DATA progress_detail TYPE string.
              progress_detail = 'Source phase progress update failed.'.
              LOOP AT progress_reported-run INTO DATA(progress_message).
                IF progress_message-%msg IS BOUND.
                  progress_detail = |{ progress_detail } { progress_message-%msg->if_message~get_text( ) }|.
                ENDIF.
              ENDLOOP.
              RAISE EXCEPTION NEW zcx_tm_fo_local_evt( iv_detail = progress_detail ).
            ENDIF.
          ENDLOOP.

          CLEAR: active_run_uuid, active_order_uuid, active_order_id.
          active_stage = 'Save'.
          assert_current_user_enabled( ).
          "The framework commits source events and run progress together.
          cl_abap_tx=>save( ).
          LOOP AT log_contexts INTO DATA(success_context).
            active_run_uuid = success_context-run_uuid.
            active_run_time = success_context-run_time.
            active_order_uuid = success_context-order_uuid.
            active_order_id = success_context-order_id.
            active_stage = 'Application log write'.
            DATA(success_text) = |Run UUID: { success_context-run_uuid }. { success_context-success_text }|.
            IF success_context-recall_info IS NOT INITIAL.
              success_text = |{ success_text } { success_context-recall_info }|.
            ENDIF.
            IF success_context-advance_run = abap_true.
              success_text = |{ success_text } Source phase completed; goods issue processing is pending. Source departure time: { success_context-source_event_at } UTC.|.
            ENDIF.
            zcl_tm_fo_evt_log=>write_success(
              iv_order_id = success_context-order_id
              iv_order_uuid = success_context-order_uuid
              iv_run_time = success_context-run_time
              iv_text = success_text
              iv_changed = success_context-changed ).
          ENDLOOP.
        ENDIF.
      CATCH cx_root INTO DATA(caught_error).
        DATA consumer_error TYPE REF TO zcx_tm_fo_local_evt.
        IF caught_error IS INSTANCE OF zcx_tm_fo_local_evt.
          consumer_error = CAST #( caught_error ).
        ELSE.
          consumer_error = NEW zcx_tm_fo_local_evt(
            iv_detail = caught_error->get_text( ) previous = caught_error ).
        ENDIF.

        "Include requests that have not yet reached their FO read when a
        "batch fails. Reading our own persisted registry does not mutate it.
        LOOP AT run_requests INTO DATA(unprocessed_request).
          IF NOT line_exists( log_contexts[ run_uuid = unprocessed_request-RunUUID ] ).
            SELECT SINGLE FROM ztm_evt_run
              FIELDS freight_order_uuid, requested_at
              WHERE run_uuid = @unprocessed_request-RunUUID
              INTO @DATA(unprocessed_run).
            IF sy-subrc = 0.
              APPEND VALUE #(
                run_uuid = unprocessed_request-RunUUID
                run_time = unprocessed_run-requested_at
                order_uuid = |{ unprocessed_run-freight_order_uuid }| )
                TO log_contexts.
            ELSE.
              APPEND VALUE #(
                run_uuid = unprocessed_request-RunUUID
                run_time = utclong_current( ) ) TO log_contexts.
            ENDIF.
          ENDIF.
        ENDLOOP.

        DATA logging_errors TYPE string.
        LOOP AT log_contexts INTO DATA(failure_context).
          DATA(failure_text) = COND string(
            WHEN active_run_uuid IS INITIAL
              OR failure_context-run_uuid = active_run_uuid
            THEN |{ active_stage } failed: { consumer_error->get_text( ) }|
            ELSE |Processing attempt aborted due to an error for run { active_run_uuid }: { consumer_error->get_text( ) }| ).
          failure_text = |Run UUID: { failure_context-run_uuid }. { failure_text } Source event changes and run updates from this attempt will be rolled back. Previously saved data is retained.|.
          TRY.
              zcl_tm_fo_evt_log=>write_failure(
                iv_order_id = failure_context-order_id
                iv_order_uuid = failure_context-order_uuid
                iv_run_time = failure_context-run_time
                iv_text = failure_text ).
            CATCH cx_root INTO DATA(logging_error).
              logging_errors = |{ logging_errors } Run { failure_context-run_uuid }: { logging_error->get_text( ) }|.
          ENDTRY.
        ENDLOOP.
        IF logging_errors IS NOT INITIAL.
          RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
            iv_detail = |{ consumer_error->get_text( ) } Application log could not be saved completely: { logging_errors }|
            previous = consumer_error ).
        ENDIF.
        RAISE EXCEPTION consumer_error.
    ENDTRY.
  ENDMETHOD.

  METHOD actual_to_utclong.
    TRY.
        CASE cl_abap_typedescr=>describe_by_data( iv_actual )->type_kind.
          WHEN cl_abap_typedescr=>typekind_utclong.
            rv_actual = iv_actual.
          WHEN cl_abap_typedescr=>typekind_packed.
            DATA packed_timestamp TYPE timestampl.
            packed_timestamp = iv_actual.
            rv_actual = cl_abap_tstmp=>tstmp2utclong( packed_timestamp ).
          WHEN cl_abap_typedescr=>typekind_char
            OR cl_abap_typedescr=>typekind_string.
            DATA(utc_text) = CONV string( iv_actual ).
            REPLACE ALL OCCURRENCES OF 'T' IN utc_text WITH ' '.
            IF utc_text CP '*Z'.
              utc_text = substring( val = utc_text len = strlen( utc_text ) - 1 ).
            ENDIF.
            rv_actual = CONV utclong( utc_text ).
          WHEN OTHERS.
            RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
              iv_detail = 'Unsupported actual source event timestamp type; no run progress was saved.' ).
        ENDCASE.
      CATCH zcx_tm_fo_local_evt INTO DATA(event_error).
        RAISE EXCEPTION event_error.
      CATCH cx_root INTO DATA(error).
        RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
          iv_detail = |Actual source event timestamp conversion failed: { error->get_text( ) }|
          previous = error ).
    ENDTRY.
  ENDMETHOD.

  METHOD assert_current_user_enabled.
    "Use the switch method already active and verified in this tenant.
    IF zcl_tm_evt_user_access=>is_current_user_enabled( ) <> abap_true.
      RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
        iv_detail = |Automatic TM processing is disabled for runtime user { cl_abap_context_info=>get_user_technical_name( ) }; no new event or goods issue operation is permitted.| ).
    ENDIF.
  ENDMETHOD.

  METHOD fill_parameters.
    "The interface excerpt exposes ReportEvent but does not contain its
    "parameter definition. Validate the known API member names at runtime
    "and support the native timestamp type without assuming JSON strings.
    ASSIGN COMPONENT 'TRANSPORDEVENTCODE'
      OF STRUCTURE cs_parameter TO FIELD-SYMBOL(<code>).
    IF sy-subrc <> 0.
      RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
        iv_detail = 'ReportEvent parameter TranspOrdEventCode is missing; inspect its abstract entity' ).
    ENDIF.
    <code> = iv_event_code.

    ASSIGN COMPONENT 'TRANSPORTATIONORDERSTOPUUID'
      OF STRUCTURE cs_parameter TO FIELD-SYMBOL(<stop_uuid>).
    IF sy-subrc <> 0.
      RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
        iv_detail = 'ReportEvent parameter TransportationOrderStopUUID is missing' ).
    ENDIF.
    <stop_uuid> = iv_stop_uuid.

    ASSIGN COMPONENT 'TRANSPORDEVTACTUALDATETIME'
      OF STRUCTURE cs_parameter TO FIELD-SYMBOL(<actual_time>).
    IF sy-subrc <> 0.
      RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
        iv_detail = 'ReportEvent parameter TranspOrdEvtActualDateTime is missing' ).
    ENDIF.
    CASE cl_abap_typedescr=>describe_by_data( <actual_time> )->type_kind.
      WHEN cl_abap_typedescr=>typekind_packed.
        <actual_time> = iv_timestamp.
      WHEN cl_abap_typedescr=>typekind_utclong.
        <actual_time> = iv_utclong.
      WHEN cl_abap_typedescr=>typekind_char
        OR cl_abap_typedescr=>typekind_string.
        DATA utc_date TYPE d.
        DATA utc_time TYPE t.
        CONVERT TIME STAMP iv_timestamp TIME ZONE 'UTC'
          INTO DATE utc_date TIME utc_time.
        <actual_time> = |{ utc_date DATE = ISO }T{ utc_time TIME = ISO }Z|.
      WHEN OTHERS.
        RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
          iv_detail = 'Unsupported ReportEvent timestamp type; inspect its abstract entity' ).
    ENDCASE.
  ENDMETHOD.
ENDCLASS.

