CLASS zcl_tm_fo_dlv_resolver DEFINITION PUBLIC FINAL CREATE PUBLIC.
  PUBLIC SECTION.
    INTERFACES if_oo_adt_classrun.
    TYPES ty_delivery_id TYPE c LENGTH 10.
    TYPES tt_delivery_ids TYPE SORTED TABLE OF ty_delivery_id WITH UNIQUE KEY table_line.
    TYPES BEGIN OF ty_link.
    TYPES item_uuid TYPE x LENGTH 16.
    TYPES item_category TYPE c LENGTH 3.
    TYPES outbound_delivery TYPE ty_delivery_id.
    TYPES source_stop_uuid TYPE x LENGTH 16.
    TYPES destination_stop_uuid TYPE x LENGTH 16.
    TYPES base_document_item TYPE string.
    TYPES base_document_item_type TYPE string.
    TYPES END OF ty_link.
    TYPES tt_links TYPE STANDARD TABLE OF ty_link WITH EMPTY KEY.
    TYPES BEGIN OF ty_issuer.
    TYPES outbound_delivery TYPE ty_delivery_id.
    TYPES reference_issuer TYPE string.
    TYPES END OF ty_issuer.
    TYPES tt_issuers TYPE SORTED TABLE OF ty_issuer WITH UNIQUE KEY outbound_delivery.
    TYPES BEGIN OF ty_result.
    TYPES freight_order_uuid TYPE i_freightordertp-TransportationOrderUUID.
    TYPES freight_order TYPE i_freightordertp-TransportationOrder.
    TYPES deliveries TYPE tt_delivery_ids.
    TYPES links TYPE tt_links.
    TYPES issuers TYPE tt_issuers.
    TYPES cargo_item_count TYPE i.
    TYPES covered_cargo_count TYPE i.
    TYPES raw_reference_count TYPE i.
    TYPES reference_coverage_complete TYPE abap_bool.
    TYPES messages TYPE string_table.
    TYPES END OF ty_result.

    CLASS-METHODS resolve
      IMPORTING iv_freight_order_uuid TYPE i_freightordertp-TransportationOrderUUID
      RETURNING VALUE(rs_result) TYPE ty_result
      RAISING zcx_tm_fo_local_evt.
    CLASS-METHODS normalize_reference
      IMPORTING iv_reference TYPE string
      RETURNING VALUE(rv_delivery_id) TYPE ty_delivery_id
      RAISING zcx_tm_fo_local_evt.
  PRIVATE SECTION.
    TYPES ty_reported TYPE RESPONSE FOR REPORTED EARLY i_freightordertp.
    CLASS-METHODS read_error_text
      IMPORTING iv_context TYPE string
                is_reported TYPE ty_reported
      RETURNING VALUE(rv_text) TYPE string.
ENDCLASS.

CLASS zcl_tm_fo_dlv_resolver IMPLEMENTATION.
  METHOD normalize_reference.
    DATA(reference) = shift_left( val = iv_reference sub = ' ' ).
    reference = shift_right( val = reference sub = ' ' ).
    IF reference CO '0123456789'.
      SHIFT reference LEFT DELETING LEADING '0'.
    ENDIF.
    IF reference IS INITIAL.
      RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
        iv_detail = 'The delivery reference is empty or contains only zeros.' ).
    ENDIF.
    rv_delivery_id = zcl_tm_im_pgi_http=>normalize_delivery_id( reference ).
  ENDMETHOD.

  METHOD read_error_text.
    rv_text = iv_context.
    LOOP AT is_reported-FreightOrder INTO DATA(root_message).
      IF root_message-%msg IS BOUND.
        rv_text = |{ rv_text } { root_message-%msg->if_message~get_text( ) }|.
      ENDIF.
    ENDLOOP.
    LOOP AT is_reported-FreightOrderItem INTO DATA(item_message).
      IF item_message-%msg IS BOUND.
        rv_text = |{ rv_text } { item_message-%msg->if_message~get_text( ) }|.
      ENDIF.
    ENDLOOP.
    LOOP AT is_reported-FreightOrderDocumentReference INTO DATA(header_ref_message).
      IF header_ref_message-%msg IS BOUND.
        rv_text = |{ rv_text } { header_ref_message-%msg->if_message~get_text( ) }|.
      ENDIF.
    ENDLOOP.
    LOOP AT is_reported-FreightOrderItemDocRef INTO DATA(item_ref_message).
      IF item_ref_message-%msg IS BOUND.
        rv_text = |{ rv_text } { item_ref_message-%msg->if_message~get_text( ) }|.
      ENDIF.
    ENDLOOP.
  ENDMETHOD.

  METHOD resolve.
    IF iv_freight_order_uuid IS INITIAL.
      RAISE EXCEPTION NEW zcx_tm_fo_local_evt( iv_detail = 'FreightOrderUUID is required for delivery resolution.' ).
    ENDIF.
    rs_result-freight_order_uuid = iv_freight_order_uuid.
    TRY.
        READ ENTITIES OF i_freightordertp
          ENTITY FreightOrder ALL FIELDS
          WITH VALUE #( ( TransportationOrderUUID = iv_freight_order_uuid ) )
          RESULT DATA(headers) FAILED DATA(header_failed) REPORTED DATA(header_reported).
        IF header_failed IS NOT INITIAL OR lines( headers ) <> 1.
          RAISE EXCEPTION NEW zcx_tm_fo_local_evt( iv_detail = read_error_text(
            iv_context = 'Freight order header read failed.' is_reported = header_reported ) ).
        ENDIF.
        rs_result-freight_order = headers[ 1 ]-TransportationOrder.
        READ ENTITIES OF i_freightordertp
          ENTITY FreightOrder BY \_FreightOrderItem ALL FIELDS
          WITH VALUE #( ( %tky = headers[ 1 ]-%tky ) )
          RESULT DATA(items) FAILED DATA(item_failed) REPORTED DATA(item_reported).
        IF item_failed IS NOT INITIAL.
          RAISE EXCEPTION NEW zcx_tm_fo_local_evt( iv_detail = read_error_text(
            iv_context = 'Freight order item read failed.' is_reported = item_reported ) ).
        ENDIF.
        READ ENTITIES OF i_freightordertp
          ENTITY FreightOrder BY \_FreightOrderDocumentReference ALL FIELDS
          WITH VALUE #( ( %tky = headers[ 1 ]-%tky ) )
          RESULT DATA(header_refs) FAILED DATA(header_ref_failed) REPORTED DATA(header_ref_reported).
        IF header_ref_failed IS NOT INITIAL.
          RAISE EXCEPTION NEW zcx_tm_fo_local_evt( iv_detail = read_error_text(
            iv_context = 'Freight order document reference read failed.' is_reported = header_ref_reported ) ).
        ENDIF.
        IF items IS NOT INITIAL.
          READ ENTITIES OF i_freightordertp
            ENTITY FreightOrderItem BY \_FreightOrderItemDocRef ALL FIELDS
            WITH CORRESPONDING #( items )
            RESULT DATA(item_refs) FAILED DATA(item_ref_failed) REPORTED DATA(item_ref_reported).
          IF item_ref_failed IS NOT INITIAL.
            RAISE EXCEPTION NEW zcx_tm_fo_local_evt( iv_detail = read_error_text(
              iv_context = 'Freight order item document reference read failed.' is_reported = item_ref_reported ) ).
          ENDIF.
        ENDIF.

        DATA item_deliveries TYPE tt_delivery_ids.
        LOOP AT items INTO DATA(item)
          WHERE TranspOrdItemCategory = 'PRD' OR TranspOrdItemCategory = 'PKG'.
          rs_result-cargo_item_count += 1.
          CLEAR item_deliveries.
          IF item-TranspBaseDocumentType = '73'.
            INSERT normalize_reference( CONV string( item-TranspBaseDocument ) ) INTO TABLE item_deliveries.
            rs_result-raw_reference_count += 1.
          ENDIF.
          LOOP AT item_refs INTO DATA(item_ref)
            WHERE TransportationOrderItemUUID = item-TransportationOrderItemUUID
              AND TranspOrdItemDocReferenceType = '73'.
            INSERT normalize_reference( CONV string( item_ref-TranspOrdItemDocReferenceId ) ) INTO TABLE item_deliveries.
            rs_result-raw_reference_count += 1.
          ENDLOOP.
          IF lines( item_deliveries ) <> 1.
            RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
              iv_detail = |Freight order { rs_result-freight_order }, cargo item { item-TransportationOrderItemUUID }: expected one explicit type-73 delivery reference; found { lines( item_deliveries ) }. Delivery resolution is incomplete.| ).
          ENDIF.
          DATA(delivery_id) = item_deliveries[ 1 ].
          INSERT delivery_id INTO TABLE rs_result-deliveries.
          APPEND VALUE #( item_uuid = item-TransportationOrderItemUUID
                          item_category = item-TranspOrdItemCategory
                          outbound_delivery = delivery_id
                          source_stop_uuid = item-SourceStopUUID
                          destination_stop_uuid = item-DestinationStopUUID
                          base_document_item = CONV string( item-TranspBaseDocumentItem )
                          base_document_item_type = CONV string( item-TranspBaseDocumentItemType ) )
            TO rs_result-links.
          rs_result-covered_cargo_count += 1.
          APPEND |Cargo item { item-TransportationOrderItemUUID } ({ item-TranspOrdItemCategory }): delivery { delivery_id }.|
            TO rs_result-messages.
        ENDLOOP.

        LOOP AT header_refs INTO DATA(header_ref) WHERE TranspOrdDocReferenceType = '73'.
          DATA(header_delivery_id) = normalize_reference( CONV string( header_ref-TranspOrdDocReferenceId ) ).
          DATA(issuer_name) = shift_right( val = CONV string( header_ref-TranspOrdDocRefIssuerName ) sub = ' ' ).
          rs_result-raw_reference_count += 1.
          IF NOT line_exists( rs_result-deliveries[ table_line = header_delivery_id ] ).
            RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
              iv_detail = |Freight order { rs_result-freight_order }: header delivery { header_delivery_id } has no resolved cargo-item link. Delivery resolution is incomplete.| ).
          ENDIF.
          READ TABLE rs_result-issuers ASSIGNING FIELD-SYMBOL(<issuer>)
            WITH TABLE KEY outbound_delivery = header_delivery_id.
          IF sy-subrc = 0.
            IF <issuer>-reference_issuer IS NOT INITIAL
               AND issuer_name IS NOT INITIAL
               AND <issuer>-reference_issuer <> issuer_name.
              RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
                iv_detail = |Delivery { header_delivery_id } has conflicting reference issuers; the target system is not resolved.| ).
            ENDIF.
            IF <issuer>-reference_issuer IS INITIAL.
              <issuer>-reference_issuer = issuer_name.
            ENDIF.
          ELSE.
            INSERT VALUE #( outbound_delivery = header_delivery_id
                            reference_issuer = issuer_name )
              INTO TABLE rs_result-issuers.
          ENDIF.
        ENDLOOP.
        rs_result-reference_coverage_complete = abap_true.
        DATA(summary) = |Freight order { rs_result-freight_order }: { lines( rs_result-deliveries ) } unique delivery candidates |
          && |from { rs_result-raw_reference_count } references; { rs_result-covered_cargo_count } |
          && |of { rs_result-cargo_item_count } cargo items covered.|.
        APPEND summary TO rs_result-messages.
      CATCH zcx_tm_fo_local_evt INTO DATA(resolution_error).
        RAISE EXCEPTION resolution_error.
      CATCH cx_root INTO DATA(error).
        RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
          iv_detail = |Freight order delivery resolution failed: { error->get_text( ) }|
          previous = error ).
    ENDTRY.
  ENDMETHOD.

  METHOD if_oo_adt_classrun~main.
    CONSTANTS fo_uuid TYPE i_freightordertp-TransportationOrderUUID
      VALUE '42010AEF822F1FD1BA986236031848F3'.
    out->write( |Runtime user: { cl_abap_context_info=>get_user_technical_name( ) }; client: { sy-mandt }.| ).
    TRY.
        DATA(result) = resolve( fo_uuid ).
        out->write( data = result name = 'FO_DELIVERY_REFERENCES' ).
        LOOP AT result-deliveries INTO DATA(delivery_id).
          DATA(classification) = zcl_tm_dlv_classifier=>classify_delivery( CONV string( delivery_id ) ).
          out->write( data = classification name = 'DELIVERY_CLASSIFICATION' ).
          IF classification-route = zcl_tm_dlv_classifier=>co_route_unknown.
            RAISE EXCEPTION NEW zcx_tm_fo_local_evt( iv_detail = classification-detail ).
          ENDIF.
        ENDLOOP.
        out->write( 'PASS: FO_DELIVERY_REFERENCES. Candidate references resolved and classifications read.' ).
      CATCH cx_root INTO DATA(error).
        out->write( |FAIL: FO_DELIVERY_REFERENCES. { error->get_text( ) }| ).
    ENDTRY.
    out->write( 'No goods issue, event, log, or processing record was created.' ).
  ENDMETHOD.
ENDCLASS.

