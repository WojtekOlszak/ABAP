CLASS zcl_tm_im_pgi_http DEFINITION
  PUBLIC FINAL CREATE PRIVATE.
  PUBLIC SECTION.
    "String input preserves length checks before conversion to a SAP key.
    TYPES ty_delivery_id TYPE string.
    TYPES BEGIN OF ty_metadata.
    TYPES etag TYPE string.
    TYPES type_name TYPE string.
    TYPES uri TYPE string.
    TYPES id TYPE string.
    TYPES END OF ty_metadata.
    TYPES BEGIN OF ty_header.
    TYPES delivery_document TYPE string.
    TYPES overall_goods_movement_status TYPE string.
    TYPES overall_picking_status TYPE string.
    TYPES meta_data TYPE ty_metadata.
    TYPES END OF ty_header.
    TYPES BEGIN OF ty_report.
    TYPES system_message_identification TYPE string.
    TYPES system_message_number TYPE string.
    TYPES system_message_type TYPE string.
    TYPES system_message_variable_1 TYPE string.
    TYPES system_message_variable_2 TYPE string.
    TYPES system_message_variable_3 TYPE string.
    TYPES system_message_variable_4 TYPE string.
    TYPES delivery_document TYPE string.
    TYPES delivery_document_item TYPE string.
    TYPES batch TYPE string.
    TYPES delivery_quantity_unit TYPE string.
    TYPES actual_delivery_quantity TYPE decfloat34.
    TYPES delivery_document_item_text TYPE string.
    TYPES material TYPE string.
    TYPES meta_data TYPE ty_metadata.
    TYPES END OF ty_report.
    TYPES tt_reports TYPE STANDARD TABLE OF ty_report WITH EMPTY KEY.
    TYPES BEGIN OF ty_result.
    TYPES posted TYPE abap_bool.
    TYPES already_completed TYPE abap_bool.
    TYPES reports TYPE tt_reports.
    TYPES END OF ty_result.

    "Keep the existing boolean API; the dispatcher can use the detailed API.
    CLASS-METHODS post_delivery
      IMPORTING io_client TYPE REF TO if_web_http_client
                iv_delivery_id TYPE ty_delivery_id
                iv_verified_im_delivery TYPE abap_bool
                iv_timeout TYPE i DEFAULT 60
      RETURNING VALUE(rv_posted) TYPE abap_bool
      RAISING zcx_tm_fo_local_evt.
    CLASS-METHODS post_delivery_detailed
      IMPORTING io_client TYPE REF TO if_web_http_client
                iv_delivery_id TYPE ty_delivery_id
                iv_verified_im_delivery TYPE abap_bool
                iv_timeout TYPE i DEFAULT 60
      RETURNING VALUE(rs_result) TYPE ty_result
      RAISING zcx_tm_fo_local_evt.
    CLASS-METHODS read_gi_status
      IMPORTING iv_delivery_id TYPE ty_delivery_id
      RETURNING VALUE(rv_status) TYPE string
      RAISING zcx_tm_fo_local_evt.

    "Pure contract helpers can be tested without a goods issue posting.
    CLASS-METHODS normalize_delivery_id
      IMPORTING iv_delivery_id TYPE ty_delivery_id
      RETURNING VALUE(rv_id) TYPE ty_delivery_id
      RAISING zcx_tm_fo_local_evt.
    CLASS-METHODS build_entity_path
      IMPORTING iv_delivery_id TYPE ty_delivery_id
      RETURNING VALUE(rv_path) TYPE string
      RAISING zcx_tm_fo_local_evt.
    CLASS-METHODS build_post_query
      IMPORTING iv_delivery_id TYPE ty_delivery_id
      RETURNING VALUE(rv_query) TYPE string
      RAISING zcx_tm_fo_local_evt.
    CLASS-METHODS decode_header
      IMPORTING iv_json TYPE string
      RETURNING VALUE(rs_header) TYPE ty_header
      RAISING zcx_tm_fo_local_evt.
    CLASS-METHODS decode_reports
      IMPORTING iv_json TYPE string
      RETURNING VALUE(rt_reports) TYPE tt_reports
      RAISING zcx_tm_fo_local_evt.
    CLASS-METHODS check_reports
      IMPORTING it_reports TYPE tt_reports
      RAISING zcx_tm_fo_local_evt.
    CLASS-METHODS format_reports
      IMPORTING it_reports TYPE tt_reports
      RETURNING VALUE(rv_text) TYPE string.

  PRIVATE SECTION.
    CLASS-METHODS assert_current_user_enabled
      RAISING zcx_tm_fo_local_evt.
    TYPES BEGIN OF ty_header_response.
    TYPES d TYPE ty_header.
    TYPES END OF ty_header_response.
    TYPES BEGIN OF ty_report_data.
    TYPES results TYPE tt_reports.
    TYPES next_page TYPE string.
    TYPES END OF ty_report_data.
    TYPES BEGIN OF ty_report_response.
    TYPES d TYPE ty_report_data.
    TYPES END OF ty_report_response.
    CLASS-METHODS encoded_delivery_key
      IMPORTING iv_delivery_id TYPE ty_delivery_id
      RETURNING VALUE(rv_key) TYPE string
      RAISING zcx_tm_fo_local_evt.
    CLASS-METHODS http_error_text
      IMPORTING io_response TYPE REF TO if_web_http_response
      RETURNING VALUE(rv_text) TYPE string
      RAISING cx_web_message_error.
ENDCLASS.

CLASS zcl_tm_im_pgi_http IMPLEMENTATION.
  METHOD assert_current_user_enabled.
    IF zcl_tm_evt_user_access=>is_current_user_enabled( ) <> abap_true.
      RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
        iv_detail = 'Automatic TM processing is disabled for the current user; no goods issue request was sent.' ).
    ENDIF.
  ENDMETHOD.

  METHOD normalize_delivery_id.
    IF iv_delivery_id IS INITIAL OR strlen( iv_delivery_id ) > 10.
      RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
        iv_detail = 'DeliveryDocument must contain between 1 and 10 characters.' ).
    ENDIF.
    DATA internal_id TYPE c LENGTH 10.
    internal_id = |{ iv_delivery_id ALPHA = IN WIDTH = 10 }|.
    rv_id = shift_right( val = CONV string( internal_id ) sub = ' ' ).
    IF rv_id IS INITIAL.
      RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
        iv_detail = 'DeliveryDocument must not be blank.' ).
    ENDIF.
  ENDMETHOD.

  METHOD encoded_delivery_key.
    DATA(delivery_id) = normalize_delivery_id( iv_delivery_id ).
    DATA(quoted_key) = replace( val = delivery_id sub = `'` with = `''` occ = 0 ).
    rv_key = cl_web_http_utility=>escape_url( unescaped = quoted_key ).
    REPLACE ALL OCCURRENCES OF `'` IN rv_key WITH '%27'.
  ENDMETHOD.

  METHOD build_entity_path.
    DATA(key) = encoded_delivery_key( iv_delivery_id ).
    rv_path = |/sap/opu/odata/sap/API_OUTBOUND_DELIVERY_SRV;v=2/A_OutbDeliveryHeader(DeliveryDocument='{ key }')|.
  ENDMETHOD.

  METHOD build_post_query.
    DATA(key) = encoded_delivery_key( iv_delivery_id ).
    rv_query = |DeliveryDocument='{ key }'|.
  ENDMETHOD.

  METHOD read_gi_status.
    DATA(delivery_id) = normalize_delivery_id( iv_delivery_id ).
    DATA lookup_id TYPE c LENGTH 10.
    lookup_id = delivery_id.
    "Read committed state directly, not the delivery RAP buffer.
    SELECT SINGLE * FROM i_outbounddeliverytp
      WHERE OutboundDelivery = @lookup_id
      INTO @DATA(delivery).
    IF sy-subrc <> 0.
      RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
        iv_detail = |Delivery { delivery_id } is unavailable; verify the document number and read authorization.| ).
    ENDIF.
    ASSIGN COMPONENT 'OVERALLGOODSMOVEMENTSTATUS'
      OF STRUCTURE delivery TO FIELD-SYMBOL(<status>).
    IF sy-subrc <> 0.
      RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
        iv_detail = 'OverallGoodsMovementStatus is not exposed by I_OutboundDeliveryTP; verify the CDS field name before enabling PGI.' ).
    ENDIF.
    rv_status = <status>.
  ENDMETHOD.

  METHOD decode_header.
    DATA response TYPE ty_header_response.
    TRY.
        DATA(mapping) = xco_cp_json=>transformation->name_replacement(
          VALUE #(
            ( old_name = 'd' new_name = 'D' )
            ( old_name = '__metadata' new_name = 'META_DATA' )
            ( old_name = 'etag' new_name = 'ETAG' )
            ( old_name = 'type' new_name = 'TYPE_NAME' )
            ( old_name = 'uri' new_name = 'URI' )
            ( old_name = 'id' new_name = 'ID' )
            ( old_name = 'DeliveryDocument' new_name = 'DELIVERY_DOCUMENT' )
            ( old_name = 'OverallGoodsMovementStatus' new_name = 'OVERALL_GOODS_MOVEMENT_STATUS' )
            ( old_name = 'OverallPickingStatus' new_name = 'OVERALL_PICKING_STATUS' ) ) ).
        xco_cp_json=>data->from_string( iv_json )->apply(
          VALUE #( ( mapping ) ) )->write_to( REF #( response ) ).
        rs_header = response-d.
        rs_header-delivery_document = normalize_delivery_id( rs_header-delivery_document ).
      CATCH zcx_tm_fo_local_evt INTO DATA(contract_error).
        RAISE EXCEPTION contract_error.
      CATCH cx_root INTO DATA(json_error).
        RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
          iv_detail = |Delivery header JSON could not be decoded: { json_error->get_text( ) }|
          previous = json_error ).
    ENDTRY.
  ENDMETHOD.

  METHOD decode_reports.
    IF iv_json IS INITIAL.
      RETURN.
    ENDIF.
    DATA response TYPE ty_report_response.
    TRY.
        DATA(mapping) = xco_cp_json=>transformation->name_replacement(
          VALUE #(
            ( old_name = 'd' new_name = 'D' )
            ( old_name = 'results' new_name = 'RESULTS' )
            ( old_name = '__next' new_name = 'NEXT_PAGE' )
            ( old_name = '__metadata' new_name = 'META_DATA' )
            ( old_name = 'etag' new_name = 'ETAG' )
            ( old_name = 'type' new_name = 'TYPE_NAME' )
            ( old_name = 'uri' new_name = 'URI' )
            ( old_name = 'id' new_name = 'ID' )
            ( old_name = 'SystemMessageIdentification' new_name = 'SYSTEM_MESSAGE_IDENTIFICATION' )
            ( old_name = 'SystemMessageNumber' new_name = 'SYSTEM_MESSAGE_NUMBER' )
            ( old_name = 'SystemMessageType' new_name = 'SYSTEM_MESSAGE_TYPE' )
            ( old_name = 'SystemMessageVariable1' new_name = 'SYSTEM_MESSAGE_VARIABLE_1' )
            ( old_name = 'SystemMessageVariable2' new_name = 'SYSTEM_MESSAGE_VARIABLE_2' )
            ( old_name = 'SystemMessageVariable3' new_name = 'SYSTEM_MESSAGE_VARIABLE_3' )
            ( old_name = 'SystemMessageVariable4' new_name = 'SYSTEM_MESSAGE_VARIABLE_4' )
            ( old_name = 'DeliveryDocument' new_name = 'DELIVERY_DOCUMENT' )
            ( old_name = 'DeliveryDocumentItem' new_name = 'DELIVERY_DOCUMENT_ITEM' )
            ( old_name = 'Batch' new_name = 'BATCH' )
            ( old_name = 'DeliveryQuantityUnit' new_name = 'DELIVERY_QUANTITY_UNIT' )
            ( old_name = 'ActualDeliveryQuantity' new_name = 'ACTUAL_DELIVERY_QUANTITY' )
            ( old_name = 'DeliveryDocumentItemText' new_name = 'DELIVERY_DOCUMENT_ITEM_TEXT' )
            ( old_name = 'Material' new_name = 'MATERIAL' ) ) ).
        xco_cp_json=>data->from_string( iv_json )->apply(
          VALUE #( ( mapping ) ) )->write_to( REF #( response ) ).
        IF response-d-next_page IS NOT INITIAL.
          RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
            iv_detail = 'PostGoodsIssue returned paged reports; the complete report set must be inspected before accepting the result.' ).
        ENDIF.
        rt_reports = response-d-results.
      CATCH zcx_tm_fo_local_evt INTO DATA(contract_error).
        RAISE EXCEPTION contract_error.
      CATCH cx_root INTO DATA(json_error).
        RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
          iv_detail = |PickingReport JSON could not be decoded: { json_error->get_text( ) }|
          previous = json_error ).
    ENDTRY.
  ENDMETHOD.

  METHOD format_reports.
    LOOP AT it_reports INTO DATA(report).
      rv_text = |{ rv_text } API message { report-system_message_type } |
        && |{ report-system_message_identification }/{ report-system_message_number }: |
        && |{ report-system_message_variable_1 } { report-system_message_variable_2 } |
        && |{ report-system_message_variable_3 } { report-system_message_variable_4 }; |
        && |delivery={ report-delivery_document }, item={ report-delivery_document_item }.|.
    ENDLOOP.
  ENDMETHOD.

  METHOD check_reports.
    LOOP AT it_reports INTO DATA(report).
      IF report-system_message_type = 'E' OR report-system_message_type = 'A'
         OR report-system_message_type = 'X'.
        RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
          iv_detail = |PostGoodsIssue reported a business error. { format_reports( it_reports ) }| ).
      ENDIF.
    ENDLOOP.
  ENDMETHOD.

  METHOD http_error_text.
    DATA(status) = io_response->get_status( ).
    rv_text = |HTTP { status-code }: { status-reason }|.
    IF status-code >= 400 AND status-code <> 401 AND status-code <> 403.
      IF io_response->get_header_field( i_name = 'Content-Type' ) CS 'application/json'.
        DATA(body) = io_response->get_text( ).
        IF strlen( body ) > 2000.
          body = substring( val = body len = 2000 ).
        ENDIF.
        rv_text = |{ rv_text } { body }|.
      ENDIF.
    ENDIF.
  ENDMETHOD.

  METHOD post_delivery.
    DATA(result) = post_delivery_detailed(
      io_client = io_client iv_delivery_id = iv_delivery_id
      iv_verified_im_delivery = iv_verified_im_delivery iv_timeout = iv_timeout ).
    rv_posted = result-posted.
  ENDMETHOD.

  METHOD post_delivery_detailed.
    assert_current_user_enabled( ).
    DATA(delivery_id) = normalize_delivery_id( iv_delivery_id ).
    DATA lookup_id TYPE c LENGTH 10.
    lookup_id = delivery_id.
    IF iv_verified_im_delivery <> abap_true.
      RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
        iv_detail = |Delivery { delivery_id } has not been verified as inventory-managed; no PGI request was sent.| ).
    ENDIF.
    IF io_client IS NOT BOUND OR iv_timeout <= 0.
      RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
        iv_detail = 'A configured HTTP client and a positive timeout are required.' ).
    ENDIF.
    DATA post_sent TYPE abap_bool.
    DATA stage TYPE string VALUE 'Delivery classification and status read'.
    TRY.
        "Presence is a veto; absence alone does not prove IM classification.
        SELECT SINGLE OutboundDeliveryOrderUUID
          FROM i_ewm_outbdelivorderheadertp
          WHERE OutboundDelivery = @lookup_id
          INTO @DATA(warehouse_order_uuid).
        IF sy-subrc = 0.
          RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
            iv_detail = |Delivery { delivery_id } is linked to a warehouse outbound delivery order; use the warehouse PGI function.| ).
        ENDIF.
        DATA(before_status) = read_gi_status( delivery_id ).
        IF before_status = 'C'.
          rs_result-already_completed = abap_true.
          RETURN.
        ENDIF.
        IF before_status <> 'A' AND before_status <> 'B'.
          RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
            iv_detail = |Delivery { delivery_id } has unsupported GI status { before_status }; no PGI request was sent.| ).
        ENDIF.

        stage = 'Current delivery header, ETag, and CSRF token read'.
        io_client->accept_cookies( i_allow = abap_true ).
        DATA(request) = io_client->get_http_request( ).
        request->set_uri_path( i_uri_path = build_entity_path( delivery_id ) ).
        request->set_query( query = '$select=DeliveryDocument,OverallGoodsMovementStatus,OverallPickingStatus' ).
        request->set_text( i_text = '' ).
        request->delete_header_field( name = 'If-Match' ).
        request->set_header_field( i_name = 'Accept' i_value = 'application/json' ).
        request->set_header_field( i_name = 'X-CSRF-Token' i_value = 'Fetch' ).
        DATA(fetch_response) = io_client->execute(
          i_method = if_web_http_client=>get i_timeout = iv_timeout ).
        DATA(fetch_status) = fetch_response->get_status( ).
        IF fetch_status-code <> 200.
          RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
            iv_detail = http_error_text( fetch_response ) ).
        ENDIF.
        DATA(header) = decode_header( fetch_response->get_text( ) ).
        IF header-delivery_document <> delivery_id.
          RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
            iv_detail = 'The HTTP response returned another delivery document; no PGI request was sent.' ).
        ENDIF.
        IF header-overall_goods_movement_status = 'C'.
          IF read_gi_status( delivery_id ) <> 'C'.
            RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
              iv_detail = 'HTTP and local delivery GI states differ; verify the target tenant and current state.' ).
          ENDIF.
          rs_result-already_completed = abap_true.
          RETURN.
        ENDIF.
        DATA(etag) = fetch_response->get_header_field( i_name = 'ETag' ).
        IF etag IS INITIAL.
          etag = header-meta_data-etag.
        ENDIF.
        DATA(csrf_token) = fetch_response->get_header_field( i_name = 'X-CSRF-Token' ).
        IF etag IS INITIAL OR csrf_token IS INITIAL.
          RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
            iv_detail = 'The delivery GET returned no ETag or CSRF token; verify service activation, authentication, and response headers.' ).
        ENDIF.

        stage = 'PostGoodsIssue HTTP request'.
        request->set_uri_path( i_uri_path = '/sap/opu/odata/sap/API_OUTBOUND_DELIVERY_SRV;v=2/PostGoodsIssue' ).
        request->set_query( query = build_post_query( delivery_id ) ).
        request->set_header_field( i_name = 'X-CSRF-Token' i_value = csrf_token ).
        request->set_header_field( i_name = 'If-Match' i_value = etag ).
        request->set_header_field( i_name = 'Content-Type' i_value = 'application/json' ).
        request->set_text( i_text = '' ).
        assert_current_user_enabled( ).
        post_sent = abap_true.
        DATA(post_response) = io_client->execute(
          i_method = if_web_http_client=>post i_timeout = iv_timeout ).
        DATA(post_status) = post_response->get_status( ).
        IF post_status-code <> 200 AND post_status-code <> 204.
          RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
            iv_detail = http_error_text( post_response ) ).
        ENDIF.
        stage = 'PickingReport business message check'.
        rs_result-reports = decode_reports( post_response->get_text( ) ).
        check_reports( rs_result-reports ).
        stage = 'Committed goods issue verification'.
        DATA(after_status) = read_gi_status( delivery_id ).
        IF after_status <> 'C'.
          RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
            iv_detail = |PostGoodsIssue returned, but delivery { delivery_id } has GI status { after_status }; completion is not confirmed. { format_reports( rs_result-reports ) }| ).
        ENDIF.
        rs_result-posted = abap_true.
      CATCH cx_root INTO DATA(error).
        DATA(detail) = |{ stage } failed for delivery { delivery_id }: { error->get_text( ) }|.
        IF post_sent = abap_true.
          detail = |{ detail } Re-read GI status before retry. A committed HTTP posting is not rolled back by the local consumer.|.
        ENDIF.
        RAISE EXCEPTION NEW zcx_tm_fo_local_evt(
          iv_detail = detail previous = error ).
    ENDTRY.
    "The caller owns the client, application logging and processing run.
  ENDMETHOD.
ENDCLASS.

