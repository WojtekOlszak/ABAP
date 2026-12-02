CLASS zcl_tm_stloc_whse_probe DEFINITION PUBLIC FINAL CREATE PUBLIC.
  PUBLIC SECTION.
    INTERFACES if_oo_adt_classrun.
ENDCLASS.

CLASS zcl_tm_stloc_whse_probe IMPLEMENTATION.
  METHOD if_oo_adt_classrun~main.
    CONSTANTS plant TYPE c LENGTH 4 VALUE '1010'.
    CONSTANTS storage_location TYPE c LENGTH 4 VALUE '101A'.

    TRY.
        out->write( |Runtime user: { cl_abap_context_info=>get_user_technical_name( ) }; client: { sy-mandt }; plant: { plant }; storage location: { storage_location }.| ).

        SELECT FROM i_storagelocation
          FIELDS *
          WHERE Plant = @plant
            AND StorageLocation = @storage_location
          INTO TABLE @DATA(storage_locations).
        out->write( data = storage_locations name = 'STORAGE_LOCATION' ).

        SELECT FROM i_ewm_plantstorlocmaptowhse
          FIELDS Plant, StorageLocation, ERPLogicalSystem,
                 EWMWarehouse, EWMAvailabilityGroup
          WHERE Plant = @plant
            AND StorageLocation = @storage_location
          INTO TABLE @DATA(warehouse_mappings).
        out->write( data = warehouse_mappings name = 'WAREHOUSE_MAPPING_ALL_ERP_SYSTEMS' ).

        IF warehouse_mappings IS INITIAL.
          out->write( 'No warehouse mapping was found for this plant and storage location in the current client.' ).
        ELSE.
          out->write( 'Warehouse mapping found. Verify the ERP logical system and warehouse before selecting the goods issue route.' ).
        ENDIF.
        out->write( 'Read-only storage location inspection completed. No event or goods issue operation was called.' ).
      CATCH cx_root INTO DATA(error).
        out->write( |Read-only storage location inspection failed: { error->get_text( ) }| ).
    ENDTRY.
  ENDMETHOD.
ENDCLASS.

