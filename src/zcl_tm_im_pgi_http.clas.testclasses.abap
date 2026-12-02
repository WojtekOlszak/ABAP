"Paste into Local Test Classes of ZCL_TM_IM_PGI_HTTP.
CLASS ltc_im_pgi_http DEFINITION FINAL
  FOR TESTING DURATION SHORT RISK LEVEL HARMLESS.
  PRIVATE SECTION.
    CLASS-METHODS header_fixture RETURNING VALUE(rv_json) TYPE string.
    CLASS-METHODS report_fixture RETURNING VALUE(rv_json) TYPE string.
    METHODS decode_v2_header FOR TESTING RAISING zcx_tm_fo_local_evt.
    METHODS decode_v2_reports FOR TESTING RAISING zcx_tm_fo_local_evt.
    METHODS reject_business_error FOR TESTING RAISING zcx_tm_fo_local_evt.
    METHODS accept_warning FOR TESTING RAISING zcx_tm_fo_local_evt.
    METHODS numeric_key FOR TESTING RAISING zcx_tm_fo_local_evt.
    METHODS alphanumeric_key FOR TESTING RAISING zcx_tm_fo_local_evt.
    METHODS quote_query_key FOR TESTING RAISING zcx_tm_fo_local_evt.
    METHODS reject_long_key FOR TESTING.
    METHODS empty_204_response FOR TESTING RAISING zcx_tm_fo_local_evt.
    METHODS reject_paged_reports FOR TESTING.
ENDCLASS.

CLASS ltc_im_pgi_http IMPLEMENTATION.
  METHOD header_fixture.
    rv_json = '{"d":{"__metadata":{"etag":"W/\u0022im-etag\u0022",'
      && '"type":"API_OUTBOUND_DELIVERY_SRV.A_OutbDeliveryHeaderType"},'
      && '"DeliveryDocument":"80000001","OverallGoodsMovementStatus":"A",'
      && '"OverallPickingStatus":"C"}}'.
  ENDMETHOD.

  METHOD report_fixture.
    rv_json = '{"d":{"results":['
      && '{"__metadata":{"type":"API_OUTBOUND_DELIVERY_SRV.PickingReport"},'
      && '"SystemMessageIdentification":"VLBAPI","SystemMessageNumber":"001",'
      && '"SystemMessageType":"W","SystemMessageVariable1":"80000001",'
      && '"SystemMessageVariable2":"10","SystemMessageVariable3":"",'
      && '"SystemMessageVariable4":"","DeliveryDocument":"80000001",'
      && '"DeliveryDocumentItem":"10","ActualDeliveryQuantity":"5.000",'
      && '"DeliveryQuantityUnit":"PC","Material":"TEST_MATERIAL",'
      && '"DeliveryDocumentItemText":"Test item","Batch":""}]}}'.
  ENDMETHOD.

  METHOD decode_v2_header.
    DATA(header) = zcl_tm_im_pgi_http=>decode_header( header_fixture( ) ).
    cl_abap_unit_assert=>assert_equals( act = header-delivery_document exp = '0080000001' ).
    cl_abap_unit_assert=>assert_equals( act = header-overall_goods_movement_status exp = 'A' ).
    cl_abap_unit_assert=>assert_equals( act = header-meta_data-etag exp = 'W/"im-etag"' ).
  ENDMETHOD.

  METHOD decode_v2_reports.
    DATA(reports) = zcl_tm_im_pgi_http=>decode_reports( report_fixture( ) ).
    cl_abap_unit_assert=>assert_equals( act = lines( reports ) exp = 1 ).
    cl_abap_unit_assert=>assert_equals( act = reports[ 1 ]-system_message_identification exp = 'VLBAPI' ).
    cl_abap_unit_assert=>assert_equals( act = reports[ 1 ]-system_message_number exp = '001' ).
    cl_abap_unit_assert=>assert_equals( act = reports[ 1 ]-actual_delivery_quantity exp = CONV decfloat34( 5 ) ).
    cl_abap_unit_assert=>assert_equals( act = reports[ 1 ]-meta_data-type_name
      exp = 'API_OUTBOUND_DELIVERY_SRV.PickingReport' ).
  ENDMETHOD.

  METHOD reject_business_error.
    DATA(json) = replace( val = report_fixture( )
      sub = '"SystemMessageType":"W"' with = '"SystemMessageType":"E"' occ = 0 ).
    DATA(reports) = zcl_tm_im_pgi_http=>decode_reports( json ).
    TRY.
        zcl_tm_im_pgi_http=>check_reports( reports ).
        cl_abap_unit_assert=>fail( msg = 'An error report must be rejected even if HTTP status was successful.' ).
      CATCH zcx_tm_fo_local_evt.
    ENDTRY.
  ENDMETHOD.

  METHOD accept_warning.
    DATA(reports) = zcl_tm_im_pgi_http=>decode_reports( report_fixture( ) ).
    zcl_tm_im_pgi_http=>check_reports( reports ).
    cl_abap_unit_assert=>assert_not_initial(
      act = zcl_tm_im_pgi_http=>format_reports( reports ) ).
  ENDMETHOD.

  METHOD numeric_key.
    cl_abap_unit_assert=>assert_equals(
      act = zcl_tm_im_pgi_http=>normalize_delivery_id( '80000001' ) exp = '0080000001' ).
  ENDMETHOD.

  METHOD alphanumeric_key.
    cl_abap_unit_assert=>assert_equals(
      act = zcl_tm_im_pgi_http=>normalize_delivery_id( 'AB123' ) exp = 'AB123' ).
  ENDMETHOD.

  METHOD quote_query_key.
    cl_abap_unit_assert=>assert_equals(
      act = zcl_tm_im_pgi_http=>build_post_query( 'AB''12' )
      exp = 'DeliveryDocument=''AB%27%2712''' ).
  ENDMETHOD.

  METHOD reject_long_key.
    TRY.
        DATA(key) = zcl_tm_im_pgi_http=>normalize_delivery_id( '12345678901' ).
        cl_abap_unit_assert=>fail( msg = 'An overlong ERP key must be rejected before conversion or posting.' ).
      CATCH zcx_tm_fo_local_evt.
    ENDTRY.
  ENDMETHOD.

  METHOD empty_204_response.
    cl_abap_unit_assert=>assert_initial(
      act = zcl_tm_im_pgi_http=>decode_reports( '' ) ).
  ENDMETHOD.

  METHOD reject_paged_reports.
    TRY.
        DATA(reports) = zcl_tm_im_pgi_http=>decode_reports(
          '{"d":{"results":[],"__next":"next-page"}}' ).
        cl_abap_unit_assert=>fail( msg = 'A paged report set must not be silently accepted.' ).
      CATCH zcx_tm_fo_local_evt.
    ENDTRY.
  ENDMETHOD.
ENDCLASS.

